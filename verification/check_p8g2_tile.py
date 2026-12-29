"""Layer3.1.conv1 single-Tile model and read-only XSim CSV verification."""
import argparse
import csv
import hashlib
import json
from pathlib import Path

DEFAULT = Path(__file__).resolve().parents[1] / "reference" / "p7f_layer3_1"
SIDE, CIN, C, LANES = 14, 256, 64, 8
CHUNKS, K, PLANE = CIN // C, 9 * C, SIDE * SIDE * CIN
SEGMENTS = 16 * CHUNKS
CASES = tuple((y, x, oc) for y, x in ((4, 4), (4, 12), (12, 4)) for oc in (0, 248))
ORDER = {
    "reuse_1x4": ((0, 1, 2, 3), (4, 5, 6, 7), (8, 9, 10, 11), (12, 13, 14, 15)),
    "reuse_2x2": ((0, 1, 4, 5), (2, 3, 6, 7), (8, 9, 12, 13), (10, 11, 14, 15)),
}
PHASES = ("load_cycles", "start_k_cycles", "wait_k_cycles", "send_post_cycles", "wait_post_cycles")

def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def signed(x, bits):
    return x - (1 << bits) if x & (1 << (bits - 1)) else x


def read_vectors(folder):
    meta = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
    require(meta["block"] == "layer3.1" and meta["shape_hwc"] == [14, 14, 256]
            and meta["prefix_channels_per_layer"] == [64, 128, 192]
            and meta["multiplier_shift"] == 24, "Expected P7-F fixture")
    require(meta["files"]["input.mem"]["sha256"] ==
            "20317cf9caa5d0f78ad8952c091d5622334c51dc8fd4ba414440a2e8daba6e7d",
            "Expected the independent P7-F input, not a network/chain fixture")
    data = {}
    for key in ("input", "weights", "biases", "multipliers", "prefix", "acc", "output", "tail"):
        name = key + ".mem"
        raw = (folder / name).read_bytes()
        desc = meta["files"][name]
        # Git can change text-file line endings. Accept only exact or LF-normalized manifest bytes.
        if hashlib.sha256(raw).hexdigest() != desc["sha256"]:
            require(hashlib.sha256(raw.replace(b"\r\n", b"\n")).hexdigest() == desc["sha256"],
                    f"{name} hash mismatch")
        if desc["bits"] == 8:
            # Python 3.6 fromhex accepts spaces, but the P7-F vectors use CRLF.
            arr = bytes.fromhex(" ".join(raw.decode("ascii").split()))
        else:
            arr = [signed(int(s, 16), 32) for s in raw.split()]
        require(len(arr) == desc["elements"], f"{name} size mismatch")
        data[key] = arr
    return data


def quant(acc, bias, multiplier):
    product = (acc + bias) * multiplier
    mag = (abs(product) + (1 << 23)) >> 24
    return min(127, max(0, mag if product >= 0 else -mag))


def coord(y, x, channel):
    if 0 <= y < SIDE and 0 <= x < SIDE:
        return (y * SIDE + x) * CIN + channel
    return None


def run(data, case, name):
    origin_y, origin_x, oc_base = case
    square = name == "reuse_2x2"
    height, width = (4, 4) if square else (3, 6)
    outputs, segments = {}, []
    pad_write = pad_feed = masked_nonzero = reqs = prefix = final = written = 0
    valid_reads = tail_reads = 0
    for group, positions in enumerate(ORDER[name]):
        gy, gx = divmod(positions[0], 4)
        acc = [[0] * LANES for _ in positions]
        for ct in range(CHUNKS):
            tags = [coord(origin_y + gy + y - 1, origin_x + gx + x - 1, ct*C + ch)
                    for y in range(height) for x in range(width) for ch in range(C)]
            window = [0 if t is None else signed(data["input"][t], 8) for t in tags]
            pad_write += tags.count(None)
            written += len(window)
            used = set()
            for slot, m in enumerate(positions):
                y, x = divmod(m, 4)
                oy, ox = origin_y + y, origin_x + x
                valid = oy < SIDE and ox < SIDE
                segments.append(dict(segment=len(segments), group_id=group, ct=ct, slot=slot, m=m,
                                     activation_writes8=len(window) if slot == 0 else 0,
                                     weight_writes64=K if slot == 0 else 0, pair_FEED=K//2))
                for k in range(0, K, 2):
                    ky, kx = divmod(k//C, 3)
                    pair = ((y - gy + ky)*width + x - gx + kx)*(C//2) + (k%C)//2
                    require(0 <= pair < len(window)//2, f"{case} {name}: bad pair {pair}")
                    used.add(pair)
                    reqs += 1
                    for j in range(2):
                        address = 2*pair + j
                        ch = ct*C + (k+j)%C
                        src = coord(oy + ky - 1, ox + kx - 1, ch)
                        require(tags[address] == src, f"{case} {name}: source mismatch m={m} ct={ct} k={k+j}")
                        raw = window[address]
                        if not valid:
                            masked_nonzero += int(raw != 0)
                        pad_feed += int(not valid or src is None)
                        value = raw if valid else 0
                        weight_base = ((3*ky+kx)*CIN + ch)*CIN + oc_base
                        for lane in range(LANES):
                            acc[slot][lane] += value * signed(data["weights"][weight_base+lane], 8)
                for lane, value in enumerate(acc[slot]):
                    oc = oc_base + lane
                    index = coord(oy, ox, oc)
                    if ct < CHUNKS-1:
                        want = data["prefix"][ct*PLANE+index] if valid else 0
                        prefix += 1
                    else:
                        want = data["acc"][index] if valid else 0
                        final += 1
                        result = quant(value, data["biases"][oc], data["multipliers"][oc])
                        golden = data["output"][index] if valid else data["tail"][oc]
                        require(result == golden and (m, lane) not in outputs,
                                f"{case} {name}: bad or duplicate output m={m} lane={lane}")
                        outputs[m, lane] = result
                        valid_reads += int(valid)
                        tail_reads += int(not valid)
                    require(value == want, f"{case} {name}: INT32 mismatch m={m} ct={ct} lane={lane}")
            require(used == set(range(len(window)//2)), f"{case} {name}: incomplete window coverage")
    require((len(segments), reqs, prefix, final, len(outputs)) == (64, 18432, 384, 128, 128),
            f"{case} {name}: incomplete coverage")
    require(valid_reads == min(4, SIDE-origin_y)*min(4, SIDE-origin_x)*LANES,
            f"{case}: unexpected valid count")
    require(tail_reads == 0 or masked_nonzero > 0, f"{case}: no nonzero masked bytes")
    counters = dict(conv=1, origin_y=origin_y, origin_x=origin_x, oc_base=oc_base, pipelined_post=1,
                    load_acks=len(segments), act_loads=16, weight_loads=16,
                    weight_writes64=sum(row["weight_writes64"] for row in segments),
                    activation_writes8=written, pad_write8=pad_write, pair_req=reqs, pair_FEED=reqs,
                    pad_feed8=pad_feed, prefix_int32=prefix, final_int32=final, post_values=128,
                    sync_int8_reads=128, errors=0, empty_acks=48, valid_reads=valid_reads,
                    tail_reads=tail_reads, masked_nonzero8=masked_nonzero)
    return counters, outputs, segments


def prediction(counts):
    load = counts["activation_writes8"] + counts["weight_writes64"] + 2*SEGMENTS + 1
    return dict(zip(PHASES, (load, SEGMENTS, 303*SEGMENTS, 16, 80)))


def tables(file, n, cases=CASES):
    rows = {(case, name): [] for case in cases for name in ORDER}
    with file.open(encoding="utf-8-sig", newline="") as f:
        for row in csv.DictReader(f):
            case = tuple(int(row[k]) for k in ("origin_y", "origin_x", "oc_base"))
            key = (case, row["variant"])
            require(key in rows, f"{file}: unexpected case {key}")
            rows[key].append(row)
    require(all(len(group) == n for group in rows.values()), f"{file}: expected {n} records per case and variant")
    return rows


def compare_counts(row, expected, label):
    for col, want in expected.items():
        require(col in row and int(row[col]) == want,
                f"{label}: {col}={row.get(col)}, expected {want}")


def check_results(folder, models, cases=CASES, prefix="p8g2"):
    perf = tables(folder/f"{prefix}_tile_perf.csv", 1, cases)
    trace = tables(folder/f"{prefix}_segments.csv", SEGMENTS, cases)
    reads = tables(folder/f"{prefix}_readback.csv", 16*LANES, cases)
    timing_ok = True
    for case in cases:
        times = []
        for name in ORDER:
            key = (case, name)
            counts, outputs, segments = models[key]
            row = perf[key][0]
            compare_counts(row, counts, key)
            for i, (record, target) in enumerate(zip(trace[key], segments)):
                compare_counts(record, target, f"{key} segment {i}")
            for i, record in enumerate(reads[key]):
                m, lane = divmod(i, LANES)
                compare_counts(record, dict(m=m, lane=lane, value=outputs[m,lane]), f"{key} read {i}")
            cycles = int(row["start_to_done"])
            require(cycles > 0 and all(int(row[s]) >= 0 for s in PHASES) and
                    sum(int(row[s]) for s in PHASES) == cycles, f"{key}: invalid FSM totals")
            delta = {k: int(row[k])-v for k, v in prediction(counts).items()}
            print(f"{key}: measured={cycles}, phase residuals={delta}")
            timing_ok &= not any(delta.values())
            times.append(cycles)
        a, b = times
        saved = a-b
        written = int(perf[case, "reuse_1x4"][0]["activation_writes8"]) - int(perf[case, "reuse_2x2"][0]["activation_writes8"])
        print(f"{case}: saved={saved}, reduction={saved/a:.6%}, speedup={a/b:.6f}x, extra_cost={written-saved}")
    print("CSV counts, schedules and outputs OK. Check the XSim PASS log separately.")
    if not timing_ok:
        raise SystemExit("REVIEW: phase timing differs from the model.")


def main(cases=CASES, prefix="p8g2"):
    parser = argparse.ArgumentParser(description=f"{prefix.upper()} {__doc__}")
    parser.add_argument("--reference", type=Path, default=DEFAULT)
    parser.add_argument("--results", type=Path, help="Directory containing the three measured XSim CSVs")
    args = parser.parse_args()
    data = read_vectors(args.reference)
    models = {}
    for case in cases:
        for name in ORDER:
            models[case, name] = run(data, case, name)
            counts = models[case, name][0]
            print(f"{case} {name} model only: cycles={sum(prediction(counts).values())}, "
                  f"activation_writes8={counts['activation_writes8']}, "
                  f"pad_write8={counts['pad_write8']}, pad_feed8={counts['pad_feed8']}, "
                  f"masked_nonzero8={counts['masked_nonzero8']}, valid/tail={counts['valid_reads']}/{counts['tail_reads']}")
        a, b = (models[case, name] for name in ORDER)
        require(a[1] == b[1], f"{case}: outputs disagree")
        for field in ("pad_feed8", "masked_nonzero8", "valid_reads", "tail_reads"):
            require(a[0][field] == b[0][field], f"{case}: {field} differs")
    print("Software check OK. No RTL simulated.")
    if args.results:
        check_results(args.results, models, cases, prefix)


if __name__ == "__main__":
    main()
