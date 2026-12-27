"""Generate two DDR inputs for the top-left layer4.0.conv2 Tile."""
import csv
from pathlib import Path
import struct
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from prepare import CHANNELS, LANES, PLANE, SIDE, positions, read_mem, signed32


def signed8(value):
    return value if value < 128 else value - 256


def reference(activation, weights, skip, bias, multiplier):
    # Independent HWC convolution with Q24 rounding, signed skip and ReLU.
    output = []
    for pos, (y, x) in enumerate(positions(0, 0)):
        sums = list(bias)
        for ky in range(3):
            for kx in range(3):
                iy, ix = y + ky - 1, x + kx - 1
                if not (0 <= iy < SIDE and 0 <= ix < SIDE):
                    continue
                a = (iy * SIDE + ix) * CHANNELS
                w = (ky * 3 + kx) * CHANNELS * LANES
                for channel in range(CHANNELS):
                    sample = activation[a + channel]
                    for lane in range(LANES):
                        sums[lane] += sample * signed8(weights[w + channel * LANES + lane])
        for lane, acc in enumerate(sums):
            product = acc * multiplier[lane]
            rounded = (abs(product) + (1 << 23)) >> 24
            if product < 0:
                rounded = -rounded
            output.append(min(127, max(0, rounded + skip[pos * LANES + lane])))
    return output


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    values = read_mem("output.mem")
    raw_weights = read_mem("weight2.mem")
    bias = [signed32(v) for v in read_mem("biases.mem")[2 * CHANNELS:2 * CHANNELS + LANES]]
    multiplier = [signed32(v) for v in read_mem("multipliers.mem")[2 * CHANNELS:2 * CHANNELS + LANES]]
    a = bytes(values[PLANE:2 * PLANE])
    # Change only the input feature map. Both cases use the same weights, skip and quantization.
    b = bytes((13 * i + 5) % 32 for i in range(PLANE))
    skip = []
    golden = []
    for y, x in positions(0, 0):
        base = (y * SIDE + x) * CHANNELS
        skip.extend(signed32(v) for v in values[base:base + LANES])
        golden.extend(values[2 * PLANE + base:2 * PLANE + base + LANES])

    # Store the selected output lanes in tap-major order. The ARM packs each
    # 64-channel slice into the order expected by the P8C loader.
    weights = b"".join(bytes(raw_weights[i:i + LANES])
                       for i in range(0, len(raw_weights), CHANNELS))
    results = [reference(inp, weights, skip, bias, multiplier) for inp in (a, b)]
    if results[0] != golden or results[0] == results[1]:
        raise ValueError("The two cases must match P7-G for A and distinguish B")

    with (out / "p9c_input.bin").open("wb") as f:
        f.write(a + b + weights)
        f.write(struct.pack("<144i", *(skip + bias + multiplier)))
    with (out / "p9c_expected.csv").open("w", encoding="ascii", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["case", "y", "x", "channel", "expected_int8"])
        for case, result in zip(("A", "B"), results):
            for pos, (y, x) in enumerate(positions(0, 0)):
                for lane in range(LANES):
                    writer.writerow([case, y, x, lane, result[pos * LANES + lane]])
    # Only the reference scores are linked into the ARM image.
    with (out / "fixture.h").open("w", encoding="ascii") as f:
        f.write("static const int8_t expected[2][P9A_OUTPUT_COUNT] = {\n")
        for result in results:
            f.write("    {" + ", ".join(map(str, result)) + "},\n")
        f.write("};\n")
    print(f"P9C reference changed at {sum(x != y for x, y in zip(*results))}/128 positions")


if __name__ == "__main__":
    main()
