"""Generate GAP/FC vectors from the P7-H layer4.1 boundary and the model checkpoint."""

import argparse
import json
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from torchvision.models import ResNet18_Weights, resnet18

from generate_p7b_downsample import emit, sha
from generate_p7c_layer2_chain import read_mem
from generate_p7d_int8_network import coefficients, requant

SIDE, CHANNELS, CLASSES, LANES = 7, 512, 1000, 8
SHAPE = (SIDE, SIDE, CHANNELS)


def stress_frame():
    position = np.arange(SIDE * SIDE)[:, None]
    channel = np.arange(CHANNELS)[None, :]
    values = np.repeat(np.arange(CHANNELS)[None, :], SIDE * SIDE, axis=0)
    values = np.select(
        [values % 5 == n for n in range(4)],
        [0, 127, position < 24, position < 25],
        default=(7 * position + channel) % 128,
    )
    return values.astype(np.int64).reshape(SHAPE)


@torch.inference_mode()
def generate(checkpoint, layer41_dir, network_manifest, out):
    torch.set_num_threads(4)
    previous = json.loads((layer41_dir / "manifest.json").read_text(encoding="utf-8"))
    network = json.loads(network_manifest.read_text(encoding="utf-8"))
    if (previous["block"] != "layer4.1" or tuple(previous["shape_hwc"]) != SHAPE
            or previous["multiplier_shift"] != 24):
        raise ValueError("Unexpected P7-H boundary contract")
    checkpoint_sha = sha(checkpoint)
    if checkpoint_sha != previous["weights_sha256"] or checkpoint_sha != network["weights_sha256"]:
        raise ValueError("Mismatched model checkpoint")
    if previous["image_sha256"] != network["image_sha256"]:
        raise ValueError("Mismatched image reference")
    input_scale = previous["block_io_scale"]
    logits_scale = network["logits_scale"]
    if input_scale != network["layers"]["layer4.1"]["scale"] or not np.isfinite(logits_scale) or logits_scale <= 0:
        raise ValueError("Invalid GAP/FC scales")

    upstream = layer41_dir / "output.mem"
    source = read_mem(upstream, previous["files"]["output.mem"], 32, (2, *SHAPE))[-1]
    if np.any((source < 0) | (source > 127)):
        raise ValueError("GAP expects the final post-ReLU INT8 tensor")
    frames = np.stack((source, stress_frame()))

    model = resnet18(weights=None).eval()
    model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True))
    weights, bias, multiplier = coefficients(model.fc.weight.double().numpy().T,
                                            model.fc.bias.double().numpy(), input_scale, logits_scale)
    if weights.shape != (CHANNELS, CLASSES):
        raise ValueError("Unexpected FC shape")
    pooled = (frames.sum(axis=(1, 2), dtype=np.int64) + (SIDE * SIDE)//2) // (SIDE * SIDE)
    raw = pooled @ weights
    if np.any((raw < -(1 << 31)) | (raw >= 1 << 31)):
        raise ValueError("FC raw sum exceeds INT32")
    logits = requant(raw, bias, multiplier)

    torch_frame = torch.from_numpy(frames.transpose(0, 3, 1, 2).copy()).double()
    torch_pool = F.adaptive_avg_pool2d(torch_frame, (1, 1)).flatten(1).round()
    np.testing.assert_array_equal(torch_pool.numpy(), pooled)
    w_fc = torch.from_numpy(weights.T.copy()).double()
    np.testing.assert_array_equal(F.linear(torch_pool, w_fc).numpy(), raw)

    # File order is group, input channel, lane. Lane 0 occupies bits 7:0.
    lane_bytes = weights.reshape(CHANNELS, CLASSES//LANES, LANES).transpose(1, 0, 2)
    shifts = np.arange(LANES, dtype=np.uint64) * 8
    packed = np.bitwise_or.reduce((lane_bytes.astype(np.uint64) & 255) << shifts, axis=2)
    top5 = np.argsort(-logits, axis=1, kind="stable")[:, :5]
    if not np.any(logits < 0) or np.array_equal(top5[0], top5[1]):
        raise ValueError("Vectors must exercise signed scores and repeated-frame results")

    out.mkdir(parents=True, exist_ok=True)
    tensors = (("fmap", frames, 8), ("pooled", pooled, 8), ("weights64", packed, 64),
               ("biases", bias, 32), ("multipliers", multiplier, 32), ("fc_acc", raw, 32),
               ("logits", logits, 32), ("top5", top5, 16))
    files = {name + ".mem": emit(out, name, data, bits) for name, data, bits in tensors}
    categories = ResNet18_Weights.IMAGENET1K_V1.meta["categories"]
    rankings = [[{"class_id": int(i), "label": categories[i], "logit_int32": int(logits[frame, i])}
                 for i in indices] for frame, indices in enumerate(top5)]
    manifest = {
        "input_source": "P7-H verified layer4.1 boundary and a deterministic GAP stress frame",
        "layer4_1_output_sha256": sha(upstream), "weights_sha256": checkpoint_sha,
        "image_sha256": previous["image_sha256"], "generator_sha256": sha(__file__),
        "input_hwc": SHAPE, "classes": CLASSES, "frame_order": ["P7-H", "stress"],
        "input_scale": input_scale, "logits_scale": logits_scale, "multiplier_shift": 24,
        "tie_break": "lower class ID first", "top5": rankings, "files": files,
    }
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print("P7-H top-5:", rankings[0])
    print("Stress top-5:", rankings[1])


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--checkpoint", type=Path, required=True)
    parser.add_argument("--layer41", type=Path, default=reference / "p7h_layer4_1")
    parser.add_argument("--network-manifest", type=Path, default=reference / "p7d_int8_network" / "manifest.json")
    parser.add_argument("--out", type=Path, default=reference / "p7i_classification_head")
    args = parser.parse_args()
    generate(args.checkpoint, args.layer41, args.network_manifest, args.out)


if __name__ == "__main__":
    main()
