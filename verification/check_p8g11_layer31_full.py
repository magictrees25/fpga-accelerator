"""P8-G11 continuous layer3.1.conv1 preflight and VCS result verification."""
import argparse
import csv
import re
import sys
from collections import Counter
from contextlib import ExitStack
from pathlib import Path

from check_p8g2_tile import (CIN, CHUNKS, DEFAULT, K, LANES, ORDER, PHASES,
                            PLANE, compare_counts, coord, quant,
                            read_vectors, require)
from check_p8g5_layer31_full import CASES, TILES, geometry

ROOT = Path(__file__).resolve().parents[1]
B, C, D, E = NAMES = ("reuse_2x2", "reuse_2x2_skip", "reuse_2x2_joint", "reuse_2x2_full_skip")
GROUPS = ORDER[B]
G_MASK = tuple(sum(1 << m for m in positions) for positions in GROUPS)
PASS = "PASS: P8-G11 layer3.1.conv1 continuous 512-tile B/C/D/E comparison"
GAP = 21
HEADERS = {
    "tile_perf": ("variant conv origin_y origin_x oc_base pipelined_post start_to_done load_acks act_loads"
                      " weight_loads weight_writes64 activation_writes8 pad_write8 pair_req pair_FEED pad_feed8"
                      " prefix_int32 final_int32 post_values sync_int8_reads errors empty_acks load_cycles"
                      " start_k_cycles wait_k_cycles send_post_cycles wait_post_cycles valid_reads tail_reads"
                      " logical_masked_nonzero8 skipped_loads zeroed_feed_pairs skip_load_en skip_compute_en"
                      " bypass_groups skipped_segments bypass_zero_lanes skip_output_en skipped_groups posted_mask"
                      " read_mask start_to_last_read tile mask start_cycle last_readback_cycle gap_cycles"
                      " reset_releases written_before written_after stale_word_mask stale_hits").split(),
    "segments": ("variant origin_y origin_x oc_base segment group_id ct slot m activation_writes8 weight_writes64"
                      " pair_FEED group_empty skip_payload zeroed_feed_pairs").split(),
    "groups": ("variant origin_y origin_x oc_base group_id group_empty bypass_compute load_cycles"
                      " load_acks activation_writes8 weight_writes64 k_starts pair_req pair_FEED array_enable_cycles"
                      " sum_writes post_starts post_writes bypass_zero_lanes illegal_activity skip_entire"
                      " read_reqs bram_reads read_responses").split(),
    "readback": ("variant origin_y origin_x oc_base m lane value req_cycle").split(),
    "layer_cycles": ("variant tiles reset_releases valid_reads tail_reads stale_words stale_hits sum_start_to_done"
                      " read_cycles gap_cycles first_start_to_last_readback").split(),
}


def check_vectors(data):
    # The first convolution occupies the first plane in the shared P7-F files.
    for oc in range(CIN):
        require(quant(0, data["biases"][oc], data["multipliers"][oc]) == data["tail"][oc],
                f"tail reference mismatch at channel {oc}")
    for idx in range(PLANE):
        oc = idx % CIN
        value = quant(data["acc"][idx], data["biases"][oc], data["multipliers"][oc])
        require(value == data["output"][idx], f"quantized reference mismatch at HWC {idx}")


def spatial_model(data, y, x, name):
    """Compute event counts from geometry, never from the DUT request stream."""
    mask, dense = geometry(data, y, x, B)
    groups, segments = [], []
    emit = pad_write = 0
    for g, positions in enumerate(GROUPS):
        empty = not (G_MASK[g] & mask)
        dropped = empty and name == E
        bypass = empty and name == D
        payload = not empty or name == B
        n = 0 if dropped or bypass else CHUNKS*4
        posts = 0 if dropped else 4
        act, wgt = (4*4*CIN, CHUNKS*K) if payload else (0, 0)
        if payload:
            gy, gx = divmod(positions[0], 4)
            pad_write += CIN*sum(coord(y+gy+dy-1, x+gx+dx-1, 0) is None
                                 for dy in range(4) for dx in range(4))
        if not dropped:
            emit |= G_MASK[g]
        for i in range(n):
            ct, slot = divmod(i, 4)
            segments.append(dict(segment=16*g+i, group_id=g, ct=ct, slot=slot, m=positions[slot],
                                 activation_writes8=1024 if payload and slot == 0 else 0,
                                 weight_writes64=K if payload and slot == 0 else 0, pair_FEED=K//2,
                                 group_empty=int(empty), skip_payload=int(not payload and slot == 0),
                                 zeroed_feed_pairs=0 if payload else K//2))
        groups.append(dict(group_id=g, group_empty=int(empty), bypass_compute=int(bypass),
                           load_cycles=act+wgt+2*n+int(g == 0), load_acks=n, activation_writes8=act,
                           weight_writes64=wgt, k_starts=n, pair_req=n*K//2, pair_FEED=n*K//2,
                           array_enable_cycles=n*302, sum_writes=n, post_starts=posts, post_writes=posts,
                           bypass_zero_lanes=32 if bypass else 0, illegal_activity=0, skip_entire=int(dropped),
                           read_reqs=posts*LANES, bram_reads=posts*LANES, read_responses=posts*LANES))

    def total(field):
        return sum(group[field] for group in groups)

    n = len(segments)
    loads = total("activation_writes8")//1024
    posts = total("post_writes")
    reads = total("read_reqs")
    phases = dict(load_cycles=total("load_cycles"), start_k_cycles=n, wait_k_cycles=303*n,
                  send_post_cycles=posts, wait_post_cycles=5*posts)
    duration = sum(phases.values())
    valid = dense["valid_reads"]
    # A skipped center contributed a full zero-padded kernel in the dense schedule.
    pad_feed = dense["pad_feed8"] - (64-n)*K
    perf = dict(conv=1, pipelined_post=1, mask=mask, start_to_done=duration, load_acks=n,
                act_loads=loads, weight_loads=loads, weight_writes64=total("weight_writes64"),
                activation_writes8=total("activation_writes8"), pad_write8=pad_write,
                pair_req=total("pair_req"), pair_FEED=total("pair_FEED"), pad_feed8=pad_feed,
                prefix_int32=n//CHUNKS*(CHUNKS-1)*LANES, final_int32=n//CHUNKS*LANES,
                post_values=posts*LANES, sync_int8_reads=reads, errors=0, empty_acks=n-loads,
                valid_reads=valid, tail_reads=reads-valid, logical_masked_nonzero8=dense["masked_nonzero8"],
                skipped_loads=16-loads, zeroed_feed_pairs=sum(s["zeroed_feed_pairs"] for s in segments),
                skip_load_en=int(name != B), skip_compute_en=int(name in (D, E)),
                bypass_groups=total("bypass_compute"), skipped_segments=64-n,
                bypass_zero_lanes=total("bypass_zero_lanes"), skip_output_en=int(name == E),
                skipped_groups=total("skip_entire"), posted_mask=emit, read_mask=emit,
                start_to_last_read=duration+reads+1, **phases)
    require(emit == (mask if name == E else 0xffff) and reads == posts*LANES and
            perf["final_int32"]+perf["bypass_zero_lanes"] == reads and pad_feed >= 0,
            f"invalid geometry at {(y, x, name)}")
    if name == B:
        for field, value in dense.items():
            if field != "masked_nonzero8":
                require(perf[field] == value, f"B vs G5 model mismatch {field} at {(y, x)}")
    return perf, segments, groups


def model(data):
    check_vectors(data)
    require(TILES == 512 and len(set(CASES)) == TILES, "invalid sweep")
    spatial = {(y, x, name): spatial_model(data, y, x, name)
               for y, x in sorted({case[:2] for case in CASES}) for name in NAMES}
    expected = {}
    counts = Counter()
    seen = set()
    for tile, (y, x, oc) in enumerate(CASES):
        mask = spatial[y, x, B][0]["mask"]
        counts[mask] += 1
        for m in range(16):
            if mask & (1 << m):
                idx = coord(y+m//4, x+m%4, oc)
                require(idx is not None, f"out of range HWC at Tile {tile}")
                for lane in range(LANES):
                    require(idx+lane not in seen, f"duplicate HWC {idx+lane}")
                    seen.add(idx+lane)
    require(counts == {0xffff: 288, 0x3333: 96, 0x00ff: 96, 0x0033: 32} and len(seen) == PLANE,
            "incomplete layer coverage")
    print("MODEL 512 Tiles per variant: interior=288 right=96 bottom=96 corner=32 HWC=50176")
    for name in NAMES:
        previous_mask = last = 0
        for tile, case in enumerate(CASES):
            y, x, oc = case
            perf, segments, groups = spatial[y, x, name]
            gap = GAP if tile else 0
            start = last+gap
            last = start+perf["start_to_last_read"]
            record = dict(perf, tile=tile, start_cycle=start, last_readback_cycle=last, gap_cycles=gap,
                          reset_releases=1, written_before=previous_mask, written_after=0,
                          stale_word_mask=previous_mask & ~perf["posted_mask"])
            expected[name, case] = (record, segments, groups)
            previous_mask = perf["posted_mask"]
        records = [expected[name, case][0] for case in CASES]
        valid = sum(r["valid_reads"] for r in records)
        tail = sum(r["tail_reads"] for r in records)
        cycles = sum(r["start_to_done"] for r in records)
        stale = sum(bin(r["stale_word_mask"]).count("1") for r in records)
        require(valid == PLANE and tail == (0 if name == E else 15360) and stale == (32 if name == E else 0),
                f"{name}: invalid coverage")
        require(last == cycles+valid+tail+TILES+(TILES-1)*GAP, f"{name}: invalid span")
        print(f"MODEL {name}: valid={valid} tail={tail} stale_words={stale} "
              f"sum_start_to_done={cycles} first_start_to_last_readback={last}")
    return expected


def check_history(expected):
    # The G5 host uses the same gap and read cadence. G9/G10 single-Tile reads
    # begin one cycle sooner, so only the compute phases and counts are shared.
    path = ROOT/"reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_layer31_conv1_full.csv"
    checked = 0
    with path.open(newline="", encoding="utf-8-sig") as f:
        for row in csv.DictReader(f):
            if row["variant"] != B:
                continue
            case = CASES[checked]
            want = expected[B, case][0]
            fields = ("tile start_cycle last_readback_cycle start_to_done valid_reads tail_reads "
                      "load_acks activation_writes8 weight_writes64 pad_write8 pad_feed8").split()
            compare_counts(row, {k: want[k] for k in fields+list(PHASES)}, f"G5 B Tile {checked}")
            require(int(row["mask"], 16) == want["mask"], f"G5 mask at Tile {checked}")
            checked += 1
    require(checked == TILES, "G5 missing B Tiles")
    print("HISTORY G5 B: 512 Tiles and continuous host timestamps matched")
    for version, stamp, size in (("p8g9", "20261230_002124", 4), ("p8g10", "20261230_141548_20876", 24)):
        path = ROOT/"reports"/(version+"_layer31_tile")/stamp/(version+"_tile_perf.csv")
        keys = set()
        with path.open(newline="", encoding="utf-8-sig") as f:
            for row in csv.DictReader(f):
                case = tuple(int(row[k]) for k in ("origin_y", "origin_x", "oc_base"))
                key = row["variant"], case
                require(key in expected and key not in keys, f"{version} unexpected key {key}")
                keys.add(key)
                want = expected[key][0]
                compare_counts(row, {k: want[k] for k in row if k in want and k != "start_to_last_read"}, key)
                require(int(row["start_to_last_read"])+1 == want["start_to_last_read"],
                        f"{version}: host read transition mismatch {key}")
        require(len(keys) == size, f"missing {version} cases")
        print(f"HISTORY {version}: {size} single-Tile records matched")


def next_row(reader, name, case=None):
    row = next(reader, None)
    label = f"{name} {case} line {reader.line_num}"
    require(row is not None and None not in row and None not in row.values(), f"{label}: missing or malformed")
    require(row["variant"] == name, f"{label}: unexpected variant {row['variant']}")
    if case is not None:
        compare_counts(row, dict(zip(("origin_y", "origin_x", "oc_base"), case)), label)
    return row


def check_results(folder, data, expected):
    log = (folder/"sim.log").read_text(encoding="utf-8", errors="replace")
    require(log.splitlines().count(PASS) == 1 and not re.search(r"(?im)^\s*(?:fatal|error|\$fatal)\b", log),
            "missing clean final PASS in sim.log")
    counts = Counter()
    baseline = {}
    totals = {}
    with ExitStack() as stack:
        readers = {}
        for kind, fields in HEADERS.items():
            path = folder/("p8g11_"+kind+".csv")
            f = stack.enter_context(path.open(newline="", encoding="utf-8-sig"))
            readers[kind] = csv.DictReader(f)
            require(readers[kind].fieldnames == fields, f"incorrect header in {path.name}")
        for name in NAMES:
            seen = set()
            summary = Counter()
            for case in CASES:
                y, x, oc = case
                want, segments, groups = expected[name, case]
                row = next_row(readers["tile_perf"], name, case)
                compare_counts(row, want, f"{name} {case} Tile {want['tile']}")
                hits = int(row["stale_hits"])
                zeroed = int(row["zeroed_feed_pairs"])
                require((0 < hits <= zeroed) if zeroed else hits == 0, f"{name} {case} stale FEED coverage")
                for kind, items in (("segments", segments), ("groups", groups)):
                    for target in items:
                        event = next_row(readers[kind], name, case)
                        compare_counts(event, target, f"{name} {case} {kind} line {readers[kind].line_num}")
                req = int(row["start_to_done"])+1
                for m in range(16):
                    if not (want["read_mask"] & (1 << m)):
                        continue
                    for lane in range(LANES):
                        req += 1
                        record = next_row(readers["readback"], name, case)
                        idx = coord(y+m//4, x+m%4, oc+lane)
                        value = data["tail"][oc+lane] if idx is None else data["output"][idx]
                        compare_counts(record, dict(m=m, lane=lane, value=value, req_cycle=req),
                                       f"{name} {case} m={m} lane={lane}")
                        if idx is not None:
                            require(idx not in seen, f"{name}: duplicate HWC {idx}")
                            seen.add(idx)
                            actual = int(record["value"])
                            if name == B:
                                baseline[idx] = actual
                            else:
                                require(actual == baseline[idx], f"{name}: B mismatch HWC {idx}")
                require(req == int(row["start_to_last_read"]), f"{name} {case} last request")
                summary["tiles"] += 1
                summary["reset_releases"] = int(row["reset_releases"])
                summary["valid_reads"] += int(row["valid_reads"])
                summary["tail_reads"] += int(row["tail_reads"])
                summary["stale_words"] += bin(int(row["stale_word_mask"])).count("1")
                summary["stale_hits"] += hits
                summary["sum_start_to_done"] += int(row["start_to_done"])
                summary["read_cycles"] += req-int(row["start_to_done"])
                summary["gap_cycles"] += int(row["gap_cycles"])
                summary["first_start_to_last_readback"] = int(row["last_readback_cycle"])
            require(len(seen) == PLANE, f"{name}: missing HWC outputs")
            require(summary["first_start_to_last_readback"] == summary["sum_start_to_done"] +
                    summary["read_cycles"] + summary["gap_cycles"], f"{name}: span mismatch")
            compare_counts(next_row(readers["layer_cycles"], name), summary, f"{name} layer totals")
            totals[name] = summary
            print(f"MEASURED {name}: " + " ".join(f"{k}={v}" for k, v in summary.items()))
        for kind, reader in readers.items():
            require(next(reader, None) is None, f"extra rows in {kind}")
            counts[kind] = reader.line_num-1
    print("Verified CSV rows:", dict(counts))
    for field in ("sum_start_to_done", "first_start_to_last_readback"):
        b = totals[B][field]
        e = totals[E][field]
        print(f"MEASURED B->E {field}: saved={b-e} reduction={100*(b-e)/b:.6f}% speedup={b/e:.6f}x")
    print("PASS: P8-G11 VCS log and all five CSV files verified")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--history", action="store_true", help="compare against local G5/G9/G10 archives")
    parser.add_argument("--results", type=Path, help="VCS result directory with sim.log and five CSVs")
    args = parser.parse_args()
    data = read_vectors(DEFAULT)
    expected = model(data)
    if args.history:
        check_history(expected)
    if args.results:
        check_results(args.results, data, expected)
    else:
        print("Preflight passed. MODEL values only; no G11 simulation data checked.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, IndexError, csv.Error) as exc:
        print("P8-G11 check failed:", exc, file=sys.stderr)
        sys.exit(1)
