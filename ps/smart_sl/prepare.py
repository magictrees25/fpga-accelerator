"""Build the P9B Smart SL ROMs and ARM/JTAG references from the P7-G fixtures."""
import csv
import hashlib
import json
from pathlib import Path
import sys

REF = Path(__file__).resolve().parents[2] / "reference/p7g_layer4_0"
OUT = Path(sys.argv[1]).resolve()
MANIFEST = json.loads((REF / "manifest.json").read_text())["files"]
SIDE = 7
CHANNELS = 512
PLANE = SIDE * SIDE * CHANNELS
LANES = 8
GROUPS = (0, 504)
# Same order as verification/p9a_xsim_bridge.c.
ORIGINS = (
    (0, 0, 0), (4, 0, 504), (0, 4, 0), (4, 4, 504),
    (4, 0, 0), (0, 0, 504), (4, 4, 0), (0, 4, 504),
)


def read_mem(name):
    data = (REF / name).read_bytes()
    meta = MANIFEST[name]
    if hashlib.sha256(data).hexdigest() != meta["sha256"]:
        raise ValueError(f"Bad fixture hash for {name}")
    values = [int(line, 16) for line in data.splitlines()]
    if len(values) != meta["elements"]:
        raise ValueError(f"Wrong element count for {name}")
    return values


def write_mem(name, values, digits):
    with (OUT / name).open("w", encoding="ascii") as file:
        for value in values:
            file.write(f"{value:0{digits}x}\n")


def pack(values, bits):
    mask = (1 << bits) - 1
    return sum((v & mask) << (i * bits) for i, v in enumerate(values))


def signed32(value):
    return value if value < 2**31 else value - 2**32


def positions(y0, x0):
    for pos in range(16):
        yield y0 + pos // 4, x0 + pos % 4


def activation_words(outputs):
    # ROM index order is spatial tile, position, 64-channel chunk, 3x3 tap, channel.
    for y0 in (0, 4):
        for x0 in (0, 4):
            for y, x in positions(y0, x0):
                for chunk in range(8):
                    for ky in range(3):
                        for kx in range(3):
                            iy, ix = y + ky - 1, x + kx - 1
                            # An invalid output position has a fully zero 3x3 window.
                            if y >= SIDE or x >= SIDE or not (0 <= iy < SIDE and 0 <= ix < SIDE):
                                yield from [0] * 64
                            else:
                                base = PLANE + (iy * SIDE + ix) * CHANNELS + chunk * 64
                                yield from outputs[base:base + 64]


def weight_words(weights):
    for group in GROUPS:
        for chunk in range(8):
            for tap in range(9):
                for channel in range(64):
                    base = (tap * CHANNELS + chunk * 64 + channel) * CHANNELS + group
                    yield pack(weights[base:base + LANES], 8)


def shortcut_words(outputs):
    for y0 in (0, 4):
        for x0 in (0, 4):
            for group in GROUPS:
                for y, x in positions(y0, x0):
                    if y >= SIDE or x >= SIDE:
                        yield 0
                    else:
                        base = (y * SIDE + x) * CHANNELS + group
                        yield pack(outputs[base:base + LANES], 32)


def write_references(outputs, tail, biases, multipliers):
    expected = []
    with (OUT / "p9b_expected.csv").open("w", encoding="ascii", newline="") as file:
        writer = csv.writer(file)
        writer.writerow(["tile", "y", "x", "channel", "valid", "expected_int8"])
        for tile, (y0, x0, group) in enumerate(ORIGINS, 1):
            for y, x in positions(y0, x0):
                valid = y < SIDE and x < SIDE
                for channel in range(group, group + LANES):
                    if valid:
                        value = outputs[2 * PLANE + (y * SIDE + x) * CHANNELS + channel]
                    else:
                        value = tail[2 * CHANNELS + channel]
                    expected.append(value)
                    writer.writerow([tile, y, x, channel, int(valid), value])

    header = ["static const struct p9a_tile_origin origins[] = {"]
    for y, x, group in ORIGINS:
        header.append(f"    {{{y}, {x}, {group}}},")
    header.append("};")
    for name, values in (("bias", biases), ("multiplier", multipliers)):
        params = [signed32(values[2 * CHANNELS + base + lane])
                  for base in GROUPS for lane in range(LANES)]
        header.append(f"static const int32_t {name}[] = {{{', '.join(map(str, params))}}};")
    header.append("static const int8_t expected[] = {")
    for start in range(0, len(expected), 16):
        header.append("    " + ", ".join(map(str, expected[start:start + 16])) + ",")
    header.append("};")
    (OUT / "fixture.h").write_text("\n".join(header) + "\n", encoding="ascii")


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    outputs = read_mem("output.mem")
    weights = read_mem("weight2.mem")
    write_mem("p9b_activation.mem", activation_words(outputs), 2)
    write_mem("p9b_weights.mem", weight_words(weights), 16)
    write_mem("p9b_skip.mem", shortcut_words(outputs), 64)
    write_references(outputs, read_mem("tail.mem"), read_mem("biases.mem"), read_mem("multipliers.mem"))


if __name__ == "__main__":
    main()
