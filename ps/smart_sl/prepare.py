"""Prepare the top-left P7-G conv2 fixture used by the single-Tile scheduler."""
from pathlib import Path
import hashlib
import json
import sys

reference = Path(__file__).resolve().parents[2] / "reference/p7g_layer4_0"
manifest = json.loads((reference / "manifest.json").read_text())["files"]
out = Path(sys.argv[1]).resolve()
out.mkdir(exist_ok=True, parents=True)


def read_mem(name):
    data = (reference / name).read_bytes()
    meta = manifest[name]
    if hashlib.sha256(data).hexdigest() != meta["sha256"]:
        raise ValueError(f"Bad fixture hash for {name}")
    values = [int(line, 16) for line in data.splitlines()]
    if len(values) != meta["elements"]:
        raise ValueError(f"Wrong element count for {name}")
    return values


def write_hex(name, data, digits):
    (out / name).write_text("".join(f"{v:0{digits}x}\n" for v in data), encoding="ascii")


def pack(values, bits):
    return sum(v << (i * bits) for i, v in enumerate(values))


def signed(v):
    return v if v < 2**31 else v - 2**32


outputs = read_mem("output.mem")
weights = read_mem("weight2.mem")
bias = read_mem("biases.mem")[1024:1032]
multiplier = read_mem("multipliers.mem")[1024:1032]
plane = 7 * 7 * 512
activation = []
skip = []
expected = []
for m in range(16):
    row, col = divmod(m, 4)
    index = (row * 7 + col) * 512
    skip.append(pack(outputs[index:index + 8], 32))
    expected.extend(outputs[2 * plane + index:2 * plane + index + 8])
    # Zero-pad the 3x3 window, one slice of 64 input channels at a time.
    for chunk in range(8):
        for ky in range(3):
            for kx in range(3):
                y, x = row + ky - 1, col + kx - 1
                if y < 0 or x < 0:
                    activation.extend([0] * 64)
                else:
                    offset = plane + (y * 7 + x) * 512 + chunk * 64
                    activation.extend(outputs[offset:offset + 64])

packed_weights = []
for chunk in range(8):
    for tap in range(9):
        for channel in range(64):
            offset = (tap * 512 + chunk * 64 + channel) * 512
            packed_weights.append(pack(weights[offset:offset + 8], 8))

if (len(activation), len(packed_weights), len(skip), len(expected)) != (73728, 4608, 16, 128):
    raise ValueError("Unexpected Tile size")
if max(activation) > 127 or max(expected) > 127:
    raise ValueError("Unexpected unsigned post-ReLU output")
write_hex("p9a_activation.mem", activation, 2)
write_hex("p9a_weights.mem", packed_weights, 16)
write_hex("p9a_skip.mem", skip, 64)
write_hex("p9a_expected.mem", expected, 2)
header = []
for name, values in [("bias", bias), ("multiplier", multiplier), ("expected", expected)]:
    ctype = "int8_t" if name == "expected" else "int32_t"
    array = ", ".join(str(signed(v)) for v in values)
    header.append(f"static const {ctype} {name}[] = {{{array}}};")
(out / "fixture.h").write_text("\n".join(header) + "\n", encoding="ascii")
