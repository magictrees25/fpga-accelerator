#!/usr/bin/env python3
"""P8-G13b layer3.1.conv2 B/E preflight and continuous VCS result audit.

The default invocation only checks inputs and predicts counts. --results also
checks the measured records, without writing to the result directory.
"""
import argparse
import csv
import re
import sys
from collections import Counter
from contextlib import ExitStack
from pathlib import Path

import check_p8g13a_conv2_tile as conv2
from check_p8g11_layer31_full import (B, E, CASES, GAP, GROUPS, HEADERS, LANES,
                                      PLANE, TILES, compare_counts, coord, next_row,
                                      require, spatial_model)

ROOT = Path(__file__).resolve().parents[1]
REPLAY = "verification_results/p8g13a_inputs/conv1_from_g11_e.mem"
G13A = "reports/p8g13a_layer31_conv2_tile/20261231_173507_12996/p8g13a_tile_perf.csv"
PASS = "PASS: P8-G13b layer3.1.conv2 continuous 512-tile B/E comparison"
RTL_FINGERPRINT = "c68f098114c9e13663a10c05b2f619072d917d754d36157b6bc2b1fdee328b42"
BE = (B, E)
RESIDUAL_FIELDS = ["nonzero_skip", "shortcut_changes", "skip_preloads"]
COLUMNS = dict(HEADERS)
COLUMNS["tile_perf"] = HEADERS["tile_perf"] + RESIDUAL_FIELDS
COLUMNS["layer_cycles"] = HEADERS["layer_cycles"] + RESIDUAL_FIELDS
COLUMNS["post_inputs"] = ("variant origin_y origin_x oc_base m lane in_acc in_bias "
                          "in_multiplier in_skip residual_en relu_en").split()


def check_inputs():
    files = (ROOT / "verification/p8g13b_layer31_full.f").read_text(encoding="ascii").splitlines()
    require(files == conv2.RTL + ["tb/p8g13a_conv2_fixture.sv",
                                  "tb/p8g13b_layer31_conv2_tile_case.sv",
                                  "tb/tb_p8g13b_layer31_conv2_full.sv"], "source list or compile order")
    require(all((ROOT / f).is_file() and (ROOT / f).stat().st_size for f in files), "empty source file")
    require(conv2.fingerprint(ROOT, conv2.RTL) == RTL_FINGERPRINT, "G9 RTL baseline mismatch")
    data = conv2.vectors(ROOT)
    mid = conv2.recover_mid(ROOT / conv2.G11, data["output"][:PLANE])
    replay = (ROOT / REPLAY).read_bytes().splitlines()
    require(len(replay) == PLANE, "G11 E replay size")
    for i, word in enumerate(replay):
        require(re.fullmatch(rb"[0-9a-fA-F]{2}", word) and int(word, 16) == mid[i] % 256,
                f"replay differs from G11 E at HWC {i}")
    print("OK G9 RTL, P7-F input hashes and 50176 G11 E conv1 replay values", flush=True)
    return data, mid


def check_reference(data, mid, expected_residual=(22182, 13728)):
    """Recompute the four partial sums and the residual result at every HWC address."""
    channels = conv2.C
    changed = []
    for oc in range(channels):
        channel = channels + oc
        tail = conv2.relu(conv2.q24(data["biases"][channel] * data["multipliers"][channel]))
        require(tail == data["tail"][channel], f"conv2 tail channel {oc}")
    for i in range(PLANE):
        pixel, oc = divmod(i, channels)
        y, x = divmod(pixel, 14)
        sums = conv2.chain_sums(mid, data["weights"], y, x, oc)
        for ct, value in enumerate(sums[:3]):
            require(value == data["prefix"][(3 + ct) * PLANE + i], f"prefix HWC {i} ct={ct}")
        require(sums[3] == data["acc"][PLANE + i], f"accumulator HWC {i}")
        channel = channels + oc
        q = conv2.q24((sums[3] + data["biases"][channel]) * data["multipliers"][channel])
        value = conv2.relu(q + data["input"][i])
        require(value == data["output"][PLANE + i], f"conv2 reference HWC {i}")
        changed.append(int(value != conv2.relu(q)))
    nonzero, altered = sum(v != 0 for v in data["input"]), sum(changed)
    require((nonzero, altered) == expected_residual, "residual signature mismatch")
    print(f"OK full integer reference: 50176 HWC, 4 sums each, {nonzero} nonzero X, {altered} changed")
    return changed


def predict(data, mid, changed, cases=CASES):
    # The G11 model uses input only to count raw nonzero bytes masked at invalid centers.
    spatial = {(y, x, name): spatial_model({"input": mid}, y, x, name)
               for y, x in sorted({case[:2] for case in cases}) for name in BE}
    predicted = {}
    seen = set()
    masks = Counter()
    for tile, (y, x, oc) in enumerate(cases):
        masks[spatial[y, x, B][0]["mask"]] += 1
        indices = []
        for m in range(16):
            for lane in range(LANES):
                i = conv2.hwc(y, x, oc, m, lane)
                if i is not None:
                    require(i not in seen, f"duplicate HWC {i}")
                    seen.add(i)
                    indices.append(i)
        for name in BE:
            perf, segments, groups = spatial[y, x, name]
            if tile:
                prev = predicted[name, cases[tile-1]][0]
                before, start, gap = prev["posted_mask"], prev["last_readback_cycle"] + GAP, GAP
            else:
                before, start, gap = 0, 0, 0
            record = dict(perf, conv=2, tile=tile, reset_releases=1, gap_cycles=gap,
                          start_cycle=start, last_readback_cycle=start + perf["start_to_last_read"],
                          written_before=before, written_after=0,
                          stale_word_mask=before & ~perf["posted_mask"], stale_hits=0,
                          nonzero_skip=sum(data["input"][i] != 0 for i in indices),
                          shortcut_changes=sum(changed[i] for i in indices), skip_preloads=16)
            require(len(indices) == record["valid_reads"], f"coverage mismatch Tile {tile}")
            predicted[name, (y, x, oc)] = (record, segments, groups)
    if cases == CASES:
        require(len(seen) == PLANE and masks == {0xffff: 288, 0x3333: 96, 0xff: 96, 0x33: 32},
                "incorrect full sweep geometry")
    return predicted


def layer_totals(records):
    summary = Counter()
    for r in records:
        summary["tiles"] += 1
        for key in ("valid_reads", "tail_reads", "stale_hits", "gap_cycles") + tuple(RESIDUAL_FIELDS):
            summary[key] += r[key]
        summary["stale_words"] += bin(r["stale_word_mask"]).count("1")
        summary["sum_start_to_done"] += r["start_to_done"]
        summary["read_cycles"] += r["start_to_last_read"] - r["start_to_done"]
        summary["reset_releases"] = r["reset_releases"]
        summary["first_start_to_last_readback"] = r["last_readback_cycle"]
    require(summary["first_start_to_last_readback"] == summary["sum_start_to_done"] +
            summary["read_cycles"] + summary["gap_cycles"], "layer timing does not reconcile")
    return summary


def check_history(expected):
    # The prior conv1 sweep used the same host cadence; G13a used an earlier first read.
    for path, size, first_read_delta in ((ROOT / conv2.G11 / "p8g11_tile_perf.csv", 2*TILES, 0),
                                         (ROOT / G13A, 16, 1)):
        seen = set()
        for row in conv2.rows(path):
            if row["variant"] not in BE:
                continue
            key = row["variant"], conv2.fields(row, *conv2.KEY[1:])
            require(key in expected and key not in seen, f"{path.name}: duplicate or unexpected {key}")
            seen.add(key)
            want = expected[key][0]
            common = {k: v for k, v in want.items() if k in row and k not in
                      ("conv", "logical_masked_nonzero8", "start_to_last_read")}
            compare_counts(row, common, f"{path.name} {key}")
            require(int(row["start_to_last_read"]) + first_read_delta == want["start_to_last_read"],
                    f"{path.name}: first read timing {key}")
            if first_read_delta:
                compare_counts(row, {"conv": 2, "logical_masked_nonzero8": want["logical_masked_nonzero8"]}, key)
        require(len(seen) == size, f"{path.name}: missing records")
        print(f"OK historical cross-check {path.name}: {size} B/E Tiles")


def show_totals(kind, totals):
    for name in BE:
        print(f"{kind} {name}: " + " ".join(f"{k}={v}" for k, v in totals[name].items()))
    for field in ("sum_start_to_done", "first_start_to_last_readback"):
        b, e = totals[B][field], totals[E][field]
        print(f"{kind} B->E {field}: saved={b-e} reduction={100*(b-e)/b:.6f}% speedup={b/e:.6f}x")


def preflight():
    data, mid = check_inputs()
    changed = check_reference(data, mid)
    expected = predict(data, mid, changed)
    check_history(expected)
    totals = {name: layer_totals(expected[name, case][0] for case in CASES) for name in BE}
    for name, tail, stale, skipped in ((B, 15360, 0, 0), (E, 0, 32, 480)):
        want = totals[name]
        require(want["tiles"] == TILES and want["valid_reads"] == PLANE and
                want["tail_reads"] == tail and want["stale_words"] == stale and
                want["reset_releases"] == 1 and want["skip_preloads"] == 16*TILES and
                sum(expected[name, case][0]["skipped_groups"] for case in CASES) == skipped,
                f"{name}: inconsistent model coverage")
    print("MODEL full=288 right=96 bottom=96 corner=32 Tiles per variant")
    show_totals("MODEL", totals)
    print("PASS: P8-G13b preflight (predictions only)")
    return data, expected

def verify_post(reader, data, name, case, groups):
    y, x, oc = case
    for group in groups:
        if group["skip_entire"]:
            continue
        for m in GROUPS[group["group_id"]]:
            for lane in range(LANES):
                i = conv2.hwc(y, x, oc, m, lane)
                channel = conv2.C + oc + lane
                row = next_row(reader, name, case)
                compare_counts(row, dict(m=m, lane=lane, in_bias=data["biases"][channel],
                                         in_multiplier=data["multipliers"][channel],
                                         in_acc=data["acc"][PLANE + i] if i is not None else 0,
                                         in_skip=data["input"][i] if i is not None else 0,
                                         residual_en=1, relu_en=1),
                               f"{name} {case} post m={m} lane={lane}")


def verify_reads(reader, data, name, case, perf, seen, baseline):
    y, x, oc = case
    req = perf["start_to_done"] + 1
    for m in range(16):
        if not (perf["read_mask"] & (1 << m)):
            continue
        for lane in range(LANES):
            req += 1
            row = next_row(reader, name, case)
            i = conv2.hwc(y, x, oc, m, lane)
            value = data["tail"][conv2.C + oc + lane] if i is None else data["output"][PLANE + i]
            compare_counts(row, dict(m=m, lane=lane, value=value, req_cycle=req),
                           f"{name} {case} read m={m} lane={lane}")
            if i is not None:
                require(i not in seen, f"{name}: duplicate HWC {i}")
                seen.add(i)
                if name == B:
                    baseline[i] = int(row["value"])
                else:
                    require(int(row["value"]) == baseline[i], f"E vs B mismatch at HWC {i}")
    require(req == perf["start_to_last_read"], f"{name} {case} last request")


def verify_tables(folder, data, expected, cases=CASES):
    """Audit ordered events, including the zero-event rows for skipped groups."""
    baseline, totals, counts = {}, {}, {}
    with ExitStack() as stack:
        readers = {}
        for kind, columns in COLUMNS.items():
            path = folder / ("p8g13b_" + kind + ".csv")
            stream = stack.enter_context(path.open(newline="", encoding="utf-8-sig"))
            readers[kind] = csv.DictReader(stream)
            require(readers[kind].fieldnames == columns, f"incorrect header in {path.name}")
        for name in BE:
            seen, measured = set(), []
            for case in cases:
                perf, segments, groups = expected[name, case]
                row = next_row(readers["tile_perf"], name, case)
                compare_counts(row, perf, f"{name} {case} Tile {perf['tile']}")
                actual = {k: int(row[k]) for k in perf}
                measured.append(actual)
                for kind, events in (("segments", segments), ("groups", groups)):
                    for target in events:
                        event = next_row(readers[kind], name, case)
                        compare_counts(event, target, f"{name} {case} {kind} line {readers[kind].line_num}")
                verify_post(readers["post_inputs"], data, name, case, groups)
                verify_reads(readers["readback"], data, name, case, actual, seen, baseline)
            require(len(seen) == sum(r["valid_reads"] for r in measured), f"{name}: HWC coverage")
            if cases == CASES:
                require(len(seen) == PLANE, f"{name}: missing HWC outputs")
            totals[name] = layer_totals(measured)
            compare_counts(next_row(readers["layer_cycles"], name), totals[name], f"{name} layer totals")
        for kind, reader in readers.items():
            require(next(reader, None) is None, f"extra rows in {kind}")
            counts[kind] = reader.line_num - 1
    print("Verified CSV rows:", counts)
    return totals


def check_results(folder, data, expected):
    log = (folder / "sim.log").read_text(encoding="utf-8", errors="replace")
    markers = [line.strip() for line in log.splitlines() if line.strip().startswith("PASS:")]
    require(markers == [PASS] and not re.search(r"(?im)^\s*(?:fatal|error|fail|\$fatal)\b", log),
            "missing clean, unique G13b PASS in sim.log")
    require(log.count("P8-G13b measured ") == 2 and
            log.count("P8-G13a G11 E replay verified 50176 HWC entries") == 1,
            "incomplete sweep or replay log")
    totals = verify_tables(folder, data, expected)
    show_totals("MEASURED", totals)
    print("PASS: P8-G13b VCS log and all six CSV files verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--results", type=Path, help="directory with sim.log and six measured CSVs")
    args = parser.parse_args()
    data, expected = preflight()
    if args.results:
        check_results(args.results, data, expected)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, IndexError, TypeError, csv.Error) as exc:
        print("P8-G13b check failed:", exc, file=sys.stderr)
        sys.exit(1)
