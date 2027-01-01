#!/usr/bin/env python3
"""P8-G13c full residual block preflight and VCS audit, Python 3.6+.

The preflight computes a reference from X and both weight sets. Measured
conv2 input is checked against the same run's conv1 output in --results.
"""
import argparse
import csv
import re
import sys
from collections import Counter
from contextlib import ExitStack
from pathlib import Path

import check_p8g11_layer31_full as g11
import check_p8g13a_conv2_tile as ref
import check_p8g13b_layer31_full as g13b

ROOT = Path(__file__).resolve().parents[1]
B, E = g11.B, g11.E
BE = (B, E)
CASES, PLANE = g11.CASES, g11.PLANE
G13B = "reports/p8g13b/p8g13b-layer31-full.4JE5EM"
HANDOFF = 25
CLOCK_NS = 10
PASS = "PASS: P8-G13c layer3.1 B/B E/E 2048 Tiles, 50176 HWC per layer, 25-cycle handoff"
BLOCK = ("variant conv1_tiles conv2_tiles conv1_first_start_ns conv1_last_read_ns "
         "conv2_first_start_ns conv2_last_read_ns conv1_span conv2_span handoff_cycles "
         "block_sum_start_to_done block_first_start_to_last_readback mid_valid "
         "conv2_input_valid final_valid").split()
HANDOFF_HEADER = "variant hwc conv1_value conv2_input first_tile".split()
require = g11.require


def check_inputs():
    paths = (ROOT / "verification/p8g13c_layer31_block.f").read_text(encoding="ascii").splitlines()
    require(paths == ref.RTL + ["tb/tb_fpga_system_top_p8f_layer3_1_tile_perf.sv",
                               "tb/p8g11_layer31_tile_case.sv", "tb/p8g13a_conv2_fixture.sv",
                               "tb/p8g13b_layer31_conv2_tile_case.sv",
                               "tb/tb_p8g13c_layer31_block.sv"], "unexpected source list or compile order")
    require(all((ROOT / path).is_file() and (ROOT / path).stat().st_size for path in paths), "missing source")
    require(ref.fingerprint(ROOT, ref.RTL) == g13b.RTL_FINGERPRINT, "G9 RTL differs from the baseline")
    data = ref.vectors(ROOT)
    print("OK G9 RTL fingerprint, P7-F manifest and all eight MEM hashes", flush=True)
    return data


def conv1_reference(data):
    """Compute M from X. The golden output is used only to check the computed values."""
    g11.check_vectors(data)
    source, weights = data["input"], data["weights"]
    mid = []
    for y in range(14):
        for x in range(14):
            taps = []
            for tap in range(9):
                pos = g11.coord(y+tap//3-1, x+tap%3-1, 0)
                if pos is not None:
                    taps.append((pos, tap*ref.C*ref.C))
            for oc in range(ref.C):
                i = len(mid)
                acc = 0
                for ct in range(4):
                    for pos, w in taps:
                        a = pos + ct*64
                        k = w + ct*64*ref.C + oc
                        acc += sum(v*b for v, b in zip(source[a:a+64], weights[k:k+64*ref.C:ref.C]))
                    want = data["prefix"][ct*PLANE+i] if ct < 3 else data["acc"][i]
                    require(acc == want, f"conv1 HWC={i} ct={ct}: {acc} != {want}")
                value = ref.relu(ref.q24((acc + data["biases"][oc])*data["multipliers"][oc]))
                require(value == data["output"][i], f"conv1 output HWC={i}")
                mid.append(value)
    require(len(mid) == PLANE, "incomplete M model")
    print("OK conv1 integer reference: 50176 HWC, four partial sums each", flush=True)
    return mid


def predict_conv1(data, cases):
    positions = sorted({case[:2] for case in cases})
    spatial = {(y, x, name): g11.spatial_model(data, y, x, name)
               for y, x in positions for name in BE}
    result = {}
    for name in BE:
        before, last = 0, 0
        for tile, case in enumerate(cases):
            y, x, _ = case
            perf, segments, groups = spatial[y, x, name]
            gap = g11.GAP if tile else 0
            start = last + gap
            last = start + perf["start_to_last_read"]
            row = dict(perf, tile=tile, start_cycle=start, last_readback_cycle=last,
                       gap_cycles=gap, reset_releases=1, written_before=before,
                       written_after=0, stale_word_mask=before & ~perf["posted_mask"], stale_hits=0)
            result[name, case] = (row, segments, groups)
            before = perf["posted_mask"]
    return result


def layer_totals(records, layer):
    # The G13b reducer also handles the common G11 timing and mask counters.
    if layer == 1:
        rows = (dict(row, nonzero_skip=0, shortcut_changes=0, skip_preloads=0) for row in records)
        summary = g13b.layer_totals(rows)
        for key in g13b.RESIDUAL_FIELDS:
            del summary[key]
        return summary
    return g13b.layer_totals(records)


def check_history(layer, model, totals):
    base, prefix = (ref.G11, "p8g11") if layer == 1 else (G13B, "p8g13b")
    folder = ROOT / base
    seen = set()
    for row in ref.rows(folder / (prefix + "_tile_perf.csv")):
        if row["variant"] not in BE:
            continue
        key = row["variant"], ref.fields(row, *ref.KEY[1:])
        require(key in model and key not in seen, f"{prefix}: unexpected Tile {key}")
        seen.add(key)
        g11.compare_counts(row, model[key][0], f"{prefix} {key}")
    require(seen == set(model), f"{prefix}: missing B/E Tiles")
    seen = set()
    for row in ref.rows(folder / (prefix + "_layer_cycles.csv")):
        name = row["variant"]
        if name in BE:
            require(name not in seen, f"{prefix}: duplicate totals {name}")
            g11.compare_counts(row, totals[name], f"{prefix} {name} totals")
            seen.add(name)
    require(seen == set(BE), f"{prefix}: incomplete layer totals")
    print(f"OK {prefix} history: {len(model)} B/E Tiles and both layer totals")


def block_totals(layers, name):
    first, second = (layers[layer][name] for layer in (1, 2))
    return dict(conv1_tiles=first["tiles"], conv2_tiles=second["tiles"],
                conv1_span=first["first_start_to_last_readback"],
                conv2_span=second["first_start_to_last_readback"],
                handoff_cycles=HANDOFF,
                block_sum_start_to_done=first["sum_start_to_done"] + second["sum_start_to_done"],
                block_first_start_to_last_readback=first["first_start_to_last_readback"] +
                HANDOFF + second["first_start_to_last_readback"],
                mid_valid=first["valid_reads"], conv2_input_valid=PLANE,
                final_valid=second["valid_reads"])


def show_blocks(label, blocks):
    for name, pair in ((B, "B/B"), (E, "E/E")):
        print(f"{label} {pair}: " + " ".join(f"{k}={v}" for k, v in blocks[name].items()))
    for key in ("block_sum_start_to_done", "block_first_start_to_last_readback"):
        b, e = blocks[B][key], blocks[E][key]
        print(f"{label} B/B->E/E {key}: saved={b-e} reduction={100*(b-e)/b:.6f}% speedup={b/e:.6f}x")


def preflight():
    data = check_inputs()
    mid = conv1_reference(data)
    changed = g13b.check_reference(data, mid)
    models = {1: predict_conv1(data, CASES), 2: g13b.predict(data, mid, changed)}
    totals = {}
    for layer, model in models.items():
        totals[layer] = {v: layer_totals((model[v, case][0] for case in CASES), layer) for v in BE}
        check_history(layer, model, totals[layer])
        for v in BE:
            require(totals[layer][v]["tiles"] == 512 and totals[layer][v]["reset_releases"] == 1 and
                    totals[layer][v]["valid_reads"] == PLANE, f"conv{layer} {v} coverage")
    blocks = {v: block_totals(totals, v) for v in BE}
    show_blocks("MODEL", blocks)
    print("PASS: P8-G13c preflight (predictions only)")
    return data, models

def read_layer(folder, layer, model, data, cases, variants=BE, prefix="p8g13c_"):
    """Check the exact event order and rebuild each layer's HWC from real responses."""
    columns = g11.HEADERS if layer == 1 else g13b.COLUMNS
    totals, outputs, counts = {}, {}, {}
    with ExitStack() as stack:
        readers = {}
        for kind, header in columns.items():
            path = folder / f"{prefix}conv{layer}_{kind}.csv"
            stream = stack.enter_context(path.open(newline="", encoding="utf-8-sig"))
            readers[kind] = csv.DictReader(stream)
            require(readers[kind].fieldnames == header, f"unexpected header in {path.name}")
        for name in variants:
            actual, outputs[name] = [], {}
            for case in cases:
                perf, segments, groups = model[name, case]
                label = f"conv{layer} {name} {case}"
                row = g11.next_row(readers["tile_perf"], name, case)
                g11.compare_counts(row, perf, label)
                measured = {key: int(row[key]) for key in perf}
                actual.append(measured)
                for kind, records in (("segments", segments), ("groups", groups)):
                    for target in records:
                        event = g11.next_row(readers[kind], name, case)
                        g11.compare_counts(event, target, f"{label} {kind} line {readers[kind].line_num}")
                if layer == 2:
                    g13b.verify_post(readers["post_inputs"], data, name, case, groups)
                y, x, oc = case
                req = measured["start_to_done"] + 1
                for m in range(16):
                    if not (measured["read_mask"] & (1 << m)):
                        continue
                    for lane in range(g11.LANES):
                        req += 1
                        event = g11.next_row(readers["readback"], name, case)
                        idx = ref.hwc(y, x, oc, m, lane)
                        offset = layer-1
                        want = (data["tail"][offset*ref.C+oc+lane] if idx is None
                                else data["output"][offset*PLANE+idx])
                        g11.compare_counts(event, dict(m=m, lane=lane, value=want, req_cycle=req),
                                           f"{label} m={m} lane={lane}")
                        if idx is not None:
                            require(idx not in outputs[name], f"{label} duplicate HWC={idx}")
                            outputs[name][idx] = int(event["value"])
                require(req == measured["start_to_last_read"], f"{label} last request")
            totals[name] = layer_totals(actual, layer)
            require(len(outputs[name]) == totals[name]["valid_reads"], f"conv{layer} {name} coverage")
            if cases == CASES:
                require(len(outputs[name]) == PLANE, f"conv{layer} {name} missing HWC")
            g11.compare_counts(g11.next_row(readers["layer_cycles"], name), totals[name],
                               f"conv{layer} {name} layer totals")
        for kind, reader in readers.items():
            require(next(reader, None) is None, f"extra conv{layer} {kind} records")
            counts[kind] = reader.line_num-1
    if len(variants) == 2:
        require(outputs[B] == outputs[E], f"conv{layer} B/B vs E/E mismatch")
        print(f"OK conv{layer} B/B vs E/E: {len(outputs[B])} HWC values per pair. CSV rows {counts}")
    else:
        print(f"OK conv{layer}: {len(outputs[variants[0]])} HWC values. CSV rows {counts}")
    return totals, outputs


def first_use(model, cases, name):
    """Derive the first activation-window write for each nonpadding HWC byte."""
    first = {}
    for tile, case in enumerate(cases):
        y, x, _ = case
        for group in model[name, case][2]:
            if group["skip_entire"]:
                continue
            m = g11.GROUPS[group["group_id"]][0]
            for dy in range(4):
                for dx in range(4):
                    base = g11.coord(y+m//4+dy-1, x+m%4+dx-1, 0)
                    if base is not None and base not in first:
                        first[base] = tile
    return first


def check_handoff(folder, mid, model, cases, variants=BE, prefix="p8g13c_"):
    path = folder / (prefix + "handoff.csv")
    seen = {name: set() for name in variants}
    first = {name: first_use(model, cases, name) for name in variants}
    with path.open(newline="", encoding="utf-8-sig") as stream:
        reader = csv.DictReader(stream)
        require(reader.fieldnames == HANDOFF_HEADER, "handoff header")
        for row in reader:
            name, i = row["variant"], int(row["hwc"])
            require(name in variants and i in mid[name] and i not in seen[name] and
                    None not in row and None not in row.values(), f"bad handoff key {name} HWC={i}")
            g11.compare_counts(row, dict(conv1_value=mid[name][i], conv2_input=mid[name][i],
                                         first_tile=first[name][i-i%ref.C]), f"{name} handoff HWC={i}")
            seen[name].add(i)
    for name in variants:
        require(len(seen[name]) == len(first[name])*ref.C, f"{name}: incomplete activation coverage")
        if cases == CASES:
            require(seen[name] == set(mid[name]), f"{name}: missing conv1 -> conv2 handoff")
    print(f"OK actual conv2 activation writes vs same-run conv1 readback: {len(seen[variants[0]])} HWC per pair")
    return seen


def check_block_times(folder, totals, seen, cases, variants=BE, prefix="p8g13c_"):
    blocks = {}
    previous_end = -1
    with (folder / (prefix + "block_cycles.csv")).open(newline="", encoding="utf-8-sig") as stream:
        reader = csv.DictReader(stream)
        require(reader.fieldnames == BLOCK, "block timing header")
        for name in variants:
            record = g11.next_row(reader, name)
            want = block_totals(totals, name)
            want["conv2_input_valid"] = len(seen[name])
            g11.compare_counts(record, want, f"{name} block totals")
            t1, r1, t2, r2 = ref.fields(record, "conv1_first_start_ns", "conv1_last_read_ns",
                                       "conv2_first_start_ns", "conv2_last_read_ns")
            require(previous_end < t1 < r1 < t2 < r2, f"{name}: overlapping or invalid timestamps")
            require((r1-t1, t2-r1, r2-t2, r2-t1) ==
                    tuple(CLOCK_NS*want[k] for k in ("conv1_span", "handoff_cycles", "conv2_span",
                                                   "block_first_start_to_last_readback")),
                    f"{name}: accepted start / read edge timing mismatch")
            previous_end = r2
            blocks[name] = {k: int(record[k]) for k in want}
        require(next(reader, None) is None, "extra block timing rows")
    if cases == CASES:
        require(sum(r["conv1_tiles"]+r["conv2_tiles"] for r in blocks.values()) == 1024*len(variants),
                "missing block Tiles")
    return blocks


def check_results(folder, data, models):
    log = (folder / "sim.log").read_text(encoding="utf-8", errors="replace")
    markers = [line.strip() for line in log.splitlines() if line.strip().startswith("PASS:")]
    require(markers == [PASS] and not re.search(r"(?im)^\s*(?:fatal|error|fail|\$fatal)\b", log),
            "missing clean, unique G13c PASS in sim.log")
    require(log.count("P8-G13c live conv1 readback -> conv2") == 1 and
            log.count(" measured tiles=512 resets=1 ") == 4 and log.count(" block handoff=25 ") == 2,
            "incomplete block log")
    totals, outputs = {}, {}
    for layer in (1, 2):
        totals[layer], outputs[layer] = read_layer(folder, layer, models[layer], data, CASES)
    seen = check_handoff(folder, outputs[1], models[2], CASES)
    blocks = check_block_times(folder, totals, seen, CASES)
    show_blocks("MEASURED", blocks)
    print("PASS: P8-G13c VCS log and all 13 CSV files verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--results", type=Path, help="directory with sim.log and 13 measured CSVs")
    args = parser.parse_args()
    data, models = preflight()
    if args.results:
        check_results(args.results, data, models)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, IndexError, TypeError, csv.Error) as exc:
        print("P8-G13c check failed:", exc, file=sys.stderr)
        sys.exit(1)
