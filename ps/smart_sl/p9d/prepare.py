"""Pack the complete layer4.0.conv2 tensor set from the P7-G reference."""
from pathlib import Path
import struct
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from prepare import CHANNELS, LANES, ORIGINS, PLANE, read_mem


def write_array(file, name, values):
    file.write(f"static const int8_t {name}[] = {{\n")
    for start in range(0, len(values), 32):
        file.write("    " + ", ".join(map(str, values[start:start + 32])) + ",\n")
    file.write("};\n")


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    features = read_mem("output.mem")
    weights = read_mem("weight2.mem")
    bias = read_mem("biases.mem")[2 * CHANNELS:]
    multiplier = read_mem("multipliers.mem")[2 * CHANNELS:]
    tail = read_mem("tail.mem")[2 * CHANNELS:]
    expected = features[2 * PLANE:]
    if len(weights) != 9 * CHANNELS * CHANNELS or len(expected) != PLANE:
        raise ValueError("Unexpected P7-G tensor dimensions")
    if len(ORIGINS) != 8 or len(set(ORIGINS)) != 8 or LANES != 8:
        raise ValueError("Unexpected P9B smoke schedule")

    # Unpadded HWC input, tap/input/output order weights, then signed INT32
    # residuals and quantization parameters. The ARM selects the Tile at runtime.
    with (out / "p9d_input.bin").open("wb") as f:
        f.write(bytes(features[PLANE:2 * PLANE]))
        f.write(bytes(weights))
        for words in (features[:PLANE], bias, multiplier):
            f.write(struct.pack(f"<{len(words)}I", *words))
    (out / "p9d_expected.bin").write_bytes(bytes(expected))
    with (out / "fixture.h").open("w", encoding="ascii") as f:
        f.write("static const struct p9a_tile_origin smoke_origins[] = {\n")
        for y, x, channel in ORIGINS:
            f.write(f"    {{{y}, {x}, {channel}}},\n")
        f.write("};\n")
        write_array(f, "expected", expected)
        write_array(f, "tail_reference", tail)


if __name__ == "__main__":
    main()
