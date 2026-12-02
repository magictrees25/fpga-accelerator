"""Generate quantized ResNet18 RGB, Stem and layer1.0.conv1 bridge vectors."""

import argparse
import json
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from PIL import Image
from torchvision.models import ResNet18_Weights, resnet18

from generate_p7b_downsample import emit, round_away, sha
from generate_p7d_int8_network import conv_params, convolution, max_pool

BRIDGE_TILES = ((0, 0, 0), (48, 48, 56))


@torch.inference_mode()
def generate(cache, network_dir, out):
    torch.set_num_threads(4)
    manifest = json.loads((network_dir / "manifest.json").read_text(encoding="utf-8"))
    checkpoint = cache / "resnet18-f37072fd.pth"
    image = cache / "dog.jpg"
    snapshots = network_dir / "reference_tensors.npz"
    for key, path in (("weights_sha256", checkpoint), ("image_sha256", image),
                      ("reference_tensors_sha256", snapshots)):
        if sha(path) != manifest[key]:
            raise ValueError(f"Mismatch against P7-D: {path}")

    input_scale = manifest["image_scale"]
    stem_scale = manifest["stage_activation_scales"]["1"]
    bridge_scale = manifest["layers"]["layer1.0.conv1"]["scale"]
    with Image.open(image) as photo:
        hwc = ResNet18_Weights.IMAGENET1K_V1.transforms()(photo.convert("RGB")).permute(1, 2, 0)
    source = np.clip(round_away(hwc.double().numpy()/input_scale), -127, 127)

    model = resnet18(weights=None).eval()
    model.load_state_dict(torch.load(checkpoint, map_location="cpu", weights_only=True))
    w, b, m = stem_params = conv_params(model.conv1, model.bn1, input_scale, stem_scale)
    raw, branch = convolution(source, stem_params, 2, 3)
    quant = np.clip(branch, 0, 127)
    pooled = max_pool(quant)
    torch_input = torch.from_numpy(quant.transpose(2, 0, 1).copy()).double()[None]
    torch_pool = F.max_pool2d(torch_input, kernel_size=3, stride=2, padding=1)
    np.testing.assert_array_equal(pooled, torch_pool[0].permute(1, 2, 0).numpy())

    block = model.layer1[0]
    w1, b1, m1 = bridge_params = conv_params(block.conv1, block.bn1, stem_scale, bridge_scale)
    raw1, branch1 = convolution(pooled, bridge_params)
    quant1 = np.clip(branch1, 0, 127)
    with np.load(snapshots) as saved:
        for name, values in (("image_int8", source), ("stem_conv", quant),
                             ("stem", pooled), ("layer1.0.conv1", quant1)):
            np.testing.assert_array_equal(values, saved[name], err_msg=name)

    def bridge_tiles(values):
        return np.stack([values[y:y+8, x:x+8, c:c+8] for y, x, c in BRIDGE_TILES])

    out.mkdir(parents=True, exist_ok=True)
    vectors = (("rgb", source, 8), ("weights", w, 8), ("biases", b, 32), ("multipliers", m, 32),
               ("raw", raw, 32), ("relu", quant, 8), ("pool", pooled, 8),
               ("bridge_weights", w1, 8), ("bridge_biases", b1, 32), ("bridge_multipliers", m1, 32),
               ("bridge_raw", bridge_tiles(raw1), 32), ("bridge_relu", bridge_tiles(quant1), 8))
    files = {name + ".mem": emit(out, name, tensor, bits) for name, tensor, bits in vectors}
    metadata = {
        "weights_sha256": manifest["weights_sha256"], "image_sha256": manifest["image_sha256"],
        "p7d_snapshots_sha256": manifest["reference_tensors_sha256"], "generator_sha256": sha(__file__),
        "input_hwc": source.shape, "conv_hwc": raw.shape, "pool_hwc": pooled.shape,
        "input_scale": input_scale, "stem_scale": stem_scale, "bridge_conv1_scale": bridge_scale,
        "bridge_tiles_y_x_c": BRIDGE_TILES, "multiplier_shift": 24, "files": files,
    }
    (out / "manifest.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(f"Stem: {raw.size} conv/ReLU, {pooled.size} pool, {bridge_tiles(quant1).size} bridge outputs")


def main():
    reference = Path(__file__).parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, required=True)
    parser.add_argument("--network-dir", type=Path, default=reference/"p7d_int8_network")
    parser.add_argument("--out", type=Path, default=reference/"p7j_stem")
    args = parser.parse_args()
    generate(args.cache, args.network_dir, args.out)


if __name__ == "__main__":
    main()
