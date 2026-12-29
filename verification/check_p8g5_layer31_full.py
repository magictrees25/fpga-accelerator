"""P8-G5 conv1 geometry preflight and read-only VCS result verification."""
import argparse
import csv
from contextlib import ExitStack
from pathlib import Path

from check_p8g2_tile import (CIN, CHUNKS, DEFAULT, K, LANES, ORDER, PHASES, PLANE,
                             SEGMENTS, SIDE, compare_counts, coord, prediction,
                             read_vectors, require)

CASES = [(y, x, oc) for y in range(0, SIDE, 4) for x in range(0, SIDE, 4)
         for oc in range(0, CIN, LANES)]
TILES = len(CASES)
READS = 16 * LANES
PASS = "PASS: P8-G5 layer3.1.conv1 full 512-tile 1x4 vs 2x2 comparison"
METRICS = ("sum_start_to_done", "first_start_to_last_readback")


def geometry(data, y, x, name):
    """Count physical window padding separately from padding at the PE inputs."""
    rows, cols = (3, 6) if name == "reuse_1x4" else (4, 4)
    pad_write = 0
    for positions in ORDER[name]:
        gy, gx = divmod(positions[0], 4)
        for dy in range(rows):
            for dx in range(cols):
                if coord(y + gy + dy - 1, x + gx + dx - 1, 0) is None:
                    pad_write += CIN
    mask = pad_feed = masked_nonzero = 0
    for m in range(16):
        oy, ox = y + m // 4, x + m % 4
        valid = coord(oy, ox, 0) is not None
        if valid:
            mask |= 1 << m
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                start = coord(oy + dy, ox + dx, 0)
                if not valid or start is None:
                    pad_feed += CIN
                if not valid and start is not None:
                    raw = data["input"][start:start+CIN]
                    masked_nonzero += CIN - raw.count(0)
    valid_reads = bin(mask).count("1") * LANES
    counts = dict(load_acks=SEGMENTS, act_loads=16, weight_loads=16, weight_writes64=16*K,
                  activation_writes8=16*rows*cols*(CIN//CHUNKS), pad_write8=pad_write,
                  pair_req=SEGMENTS*K//2, pair_FEED=SEGMENTS*K//2, pad_feed8=pad_feed,
                  prefix_int32=(CHUNKS-1)*READS, final_int32=READS, post_values=READS,
                  sync_int8_reads=READS, errors=0, empty_acks=SEGMENTS-16,
                  valid_reads=valid_reads, tail_reads=READS-valid_reads, masked_nonzero8=masked_nonzero)
    return mask, counts


def preflight(data):
    require(TILES == 512 and len(set(CASES)) == TILES, "Invalid Tile sweep")
    models = {}
    for name in ORDER:
        for y, x, _ in CASES[::CIN//LANES]:
            models[name, y, x] = geometry(data, y, x, name)
        counts = [models[name, y, x][1] for y, x, _ in CASES]
        valid = sum(c["valid_reads"] for c in counts)
        tail = sum(c["tail_reads"] for c in counts)
        require(valid == PLANE and valid + tail == TILES*READS, f"{name}: geometry coverage")
        writes = sum(c["activation_writes8"] for c in counts)
        cycles = sum(sum(prediction(c).values()) for c in counts)
        # P8-F host model: 129 cycles to the last read, then 21 cycles to the next start.
        span = cycles + TILES*129 + (TILES-1)*21
        print(f"MODEL {name} tiles={TILES} valid={valid} tail={tail} activation_writes8={writes} "
              f"sum_start_to_done={cycles} first_start_to_last_readback={span}")
    return models


def next_row(reader, label, name, case):
    row = next(reader, None)
    require(row is not None and None not in row and None not in row.values(), f"{label}: missing or malformed row")
    require(row["variant"] == name, f"{label}: wrong variant")
    compare_counts(row, dict(zip(("origin_y", "origin_x", "oc_base"), case)), label)
    return row


def check_segments(trace, name, case, counts):
    for segment in range(SEGMENTS):
        group, rem = divmod(segment, CHUNKS*4)
        ct, slot = divmod(rem, 4)
        label = f"{name} {case} segment {segment}"
        row = next_row(trace, label, name, case)
        compare_counts(row, dict(segment=segment, group_id=group, ct=ct, slot=slot,
                                 m=ORDER[name][group][slot], pair_FEED=K//2,
                                 activation_writes8=counts["activation_writes8"]//16 if slot == 0 else 0,
                                 weight_writes64=K if slot == 0 else 0), label)


def check_reads(reads, data, name, case, hwc):
    y, x, oc = case
    for i in range(READS):
        m, lane = divmod(i, LANES)
        label = f"{name} {case} read {i}"
        row = next_row(reads, label, name, case)
        index = coord(y + m//4, x + m%4, oc + lane)
        expected = data["tail"][oc+lane] if index is None else data["output"][index]
        compare_counts(row, dict(m=m, lane=lane, value=expected), label)
        if index is not None:
            require(hwc[index] is None, f"{label}: duplicate HWC index {index}")
            hwc[index] = int(row["value"])


def check_cycles(reader, totals):
    for i, metric in enumerate(METRICS):
        row = next(reader, None)
        require(row is not None and row["metric"] == metric, f"Missing cycle metric {metric}")
        a, b = (totals[name][i] for name in ORDER)
        compare_counts(row, dict(reuse_1x4=a, reuse_2x2=b, saved_cycles=a-b), metric)
        require(abs(float(row["reduction_pct"]) - 100*(a-b)/a) < 0.000001 and
                abs(float(row["speedup"]) - a/b) < 0.000001, f"{metric}: ratio mismatch")
        print(f"MEASURED {metric} 1x4={a} 2x2={b} saved_cycles={a-b} reduction={1-b/a:.6%} speedup={a/b:.6f}x")


def verify(folder, data, models):
    log = (folder / "sim.log").read_text(encoding="utf-8", errors="replace")
    require(log.count(PASS) == 1 and "fatal" not in log.lower(), "Missing clean P8-G5 PASS in sim.log")
    totals, outputs, writes = {}, {}, {}
    timing_differences = 0
    with ExitStack() as stack:
        def table(name):
            return csv.DictReader(stack.enter_context((folder / name).open(encoding="utf-8-sig", newline="")))

        perf = table("p8g5_layer31_conv1_full.csv")
        trace = table("p8g5_segments.csv")
        reads = table("p8g5_readback.csv")
        cycles = table("p8g5_layer31_conv1_full_cycles.csv")
        for name in ORDER:
            hwc = [None] * PLANE
            total = last = written = 0
            for tile, case in enumerate(CASES):
                label = f"{name} tile {tile} {case}"
                row = next_row(perf, label, name, case)
                mask, counts = models[name, case[0], case[1]]
                compare_counts(row, dict(counts, tile=tile), label)
                require(int(row["mask"], 16) == mask, f"{label}: mask mismatch")
                start, elapsed, end = (int(row[key]) for key in
                                       ("start_cycle", "start_to_done", "last_readback_cycle"))
                require((start == 0 if tile == 0 else start > last) and elapsed > 0 and end > start+elapsed,
                        f"{label}: overlapping or invalid timestamps")
                phases = {key: int(row[key]) for key in PHASES}
                require(min(phases.values()) >= 0 and sum(phases.values()) == elapsed, f"{label}: FSM sum mismatch")
                if phases != prediction(counts) or end-start-elapsed != 129 or (tile and start-last != 21):
                    timing_differences += 1
                total += elapsed
                last = end
                written += int(row["activation_writes8"])
                check_segments(trace, name, case, counts)
                check_reads(reads, data, name, case, hwc)
            require(None not in hwc, f"{name}: missing HWC output")
            outputs[name] = hwc
            totals[name] = total, last
            writes[name] = written
        require(outputs["reuse_1x4"] == outputs["reuse_2x2"], "HWC mismatch between layouts")
        check_cycles(cycles, totals)
        for reader in (perf, trace, reads, cycles):
            require(next(reader, None) is None, "Unexpected extra CSV records")

    saved = writes["reuse_1x4"] - writes["reuse_2x2"]
    print(f"MEASURED saved_bytes={saved} compute_extra_cost={saved - totals['reuse_1x4'][0] + totals['reuse_2x2'][0]} "
          f"span_extra_cost={saved - totals['reuse_1x4'][1] + totals['reuse_2x2'][1]}")
    print(f"CSV OK: {2*TILES} Tiles, {2*TILES*SEGMENTS} segments, {2*TILES*READS} reads, {PLANE} matching HWC values")
    if timing_differences:
        raise SystemExit(f"REVIEW: {timing_differences} Tiles differ from the predicted phases or host intervals.")
    print("PASS: P8-G5 VCS log and all four CSV files verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--results", type=Path, help="VCS run directory containing sim.log and four CSV files")
    args = parser.parse_args()
    data = read_vectors(DEFAULT)
    models = preflight(data)
    if args.results:
        verify(args.results, data, models)


if __name__ == "__main__":
    main()
