"""Read-only P8-G6/G7/G8/G9 model and CSV checks. Requires the original P8G5 project."""
import argparse
import csv
import importlib.util
from decimal import Decimal
from pathlib import Path

BASE = Path(__file__).resolve().parent / "P8G5"
JOINT = "reuse_2x2_joint"
FULL = "reuse_2x2_full_skip"
CASE = (12, 12, 0)
LINE, SQUARE, SKIP = "reuse_1x4", "reuse_2x2", "reuse_2x2_skip"


def require(test, message):
    if not test:
        raise ValueError(message)


def load_model(repo):
    path = repo / "verification" / "check_p8g2_tile.py"
    require(path.is_file(), f"Missing {path}. Use --repo <P8G5 root>.")
    spec = importlib.util.spec_from_file_location("p8g2_reference", str(path))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def phases(counts):
    """Same G4 host timing, but count only executed LOAD/START_K/WAIT_K visits."""
    n = counts["load_acks"]
    load = counts["activation_writes8"] + counts["weight_writes64"] + 2*n + 1
    posts, extra = divmod(counts["post_values"], 8)
    require(extra == 0, "post lane count")
    return dict(load_cycles=load, start_k_cycles=n, wait_k_cycles=303*n,
                send_post_cycles=posts, wait_post_cycles=5*posts)


def group_trace(trace, masks, mask, bypass):
    # Each row includes the four physical posts, even if there are no K events.
    result = []
    for g, bits in enumerate(masks):
        empty = not (mask & bits)
        direct = bypass and empty
        events = [row for row in trace if row["group_id"] == g]
        n = len(events)
        require(n == (0 if direct else 16), f"g={g}: wrong number of executed segments")
        aw = sum(row["activation_writes8"] for row in events)
        ww = sum(row["weight_writes64"] for row in events)
        pairs = sum(row["pair_FEED"] for row in events)
        # For this corner, group 0 is live and gets the single DR_FIRST_LOAD cycle.
        result.append(dict(group_id=g, group_empty=int(empty), bypass_compute=int(direct),
                           load_cycles=aw+ww+2*n+int(g == 0), load_acks=n,
                           activation_writes8=aw, weight_writes64=ww, k_starts=n,
                           pair_req=pairs, pair_FEED=pairs, array_enable_cycles=302*n,
                           sum_writes=n, post_starts=4, post_writes=4,
                           bypass_zero_lanes=32 if direct else 0, illegal_activity=0))
    return result


def joint_model(ref, data, load_only, masks, mask):
    """Drop whole empty groups, preserving logical segment IDs and physical posts."""
    counts, golden, original = load_only
    trace = [row.copy() for row in original if mask & masks[row["group_id"]]]
    stats = dict(counts)
    stats["load_acks"] = len(trace)
    stats["empty_acks"] = len(trace) - stats["act_loads"]
    stats["pair_FEED"] = sum(row["pair_FEED"] for row in trace)
    stats["pair_req"] = stats["pair_FEED"]
    stats["zeroed_feed_pairs"] = sum(row["zeroed_feed_pairs"] for row in trace)
    stats["prefix_int32"] = 8*sum(row["ct"] < 3 for row in trace)
    stats["final_int32"] = 8*sum(row["ct"] == 3 for row in trace)
    y, x, oc = CASE
    # Count padding only on FEED events that still occur.
    pad = 0
    for row in trace:
        m = row["m"]
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                if not (mask & (1 << m)) or ref.coord(y+m//4+dy, x+m%4+dx, 0) is None:
                    pad += ref.C
    stats["pad_feed8"] = pad
    # The bypass supplies INT32 zero to requantization, not a zero output byte.
    outputs = dict(golden)
    for g, positions in enumerate(ref.ORDER[SQUARE]):
        if mask & masks[g]:
            continue
        for m in positions:
            for lane in range(8):
                ch = oc+lane
                value = ref.quant(0, data["biases"][ch], data["multipliers"][ch])
                require(value == data["tail"][ch] == golden[m, lane],
                        f"zero-to-post mismatch m={m}, lane={lane}")
                outputs[m, lane] = value
    require(sum(row["activation_writes8"] for row in trace) == stats["activation_writes8"]
            and sum(row["weight_writes64"] for row in trace) == stats["weight_writes64"],
            "joint bypass removed live data")
    return stats, outputs, trace


def g9_models(triple, masks, mask):
    """Keep real K events, but omit posts, output writes and reads for E's empty groups."""
    result = {}
    for name in (SQUARE, SKIP, JOINT, FULL):
        # D and E execute the same K schedule. Only D produces a tail for empty groups.
        counts, reference, trace, groups = triple[JOINT if name == FULL else name]
        emitted = 0
        activity = []
        for bits, old in zip(masks, groups):
            drop = name == FULL and not (mask & bits)
            row = dict(old, skip_entire=int(drop))
            if drop:
                require(not any(old[k] for k in ("load_acks", "load_cycles", "k_starts", "sum_writes",
                                                 "array_enable_cycles", "pair_req", "pair_FEED")),
                        "dropped group still computes")
                row.update(bypass_compute=0, post_starts=0, post_writes=0, bypass_zero_lanes=0)
            else:
                emitted |= bits
            nr = 8 * row["post_writes"]
            row.update(read_reqs=nr, bram_reads=nr, read_responses=nr)
            activity.append(row)

        # Select original physical addresses. E uses m=0,1,4,5, not a dense range 0..3.
        outputs = {key: val for key, val in reference.items() if emitted & (1 << key[0])}
        valid_reads = sum(bool(mask & (1 << m)) for m, lane in outputs)
        stats = dict(counts, skip_output_en=int(name == FULL),
                     skipped_groups=sum(row["skip_entire"] for row in activity),
                     bypass_groups=sum(row["bypass_compute"] for row in activity),
                     bypass_zero_lanes=sum(row["bypass_zero_lanes"] for row in activity),
                     posted_mask=emitted, read_mask=emitted,
                     post_values=8*sum(row["post_writes"] for row in activity),
                     sync_int8_reads=len(outputs), valid_reads=valid_reads,
                     tail_reads=len(outputs)-valid_reads)
        require(valid_reads == 32 and emitted == (mask if name == FULL else 0xffff),
                f"{name}: unexpected output addresses")
        require(stats["post_values"] == len(outputs) == stats["final_int32"] + stats["bypass_zero_lanes"],
                f"{name}: post coverage")
        require(stats["skipped_loads"] == sum(s["skip_payload"] for s in trace)
                + 4*(stats["bypass_groups"] + stats["skipped_groups"]), f"{name}: load coverage")
        # FULL_LAYER=0, first read address sampled one cycle after done, one request per cycle.
        stats["start_to_last_read"] = sum(phases(stats).values()) + len(outputs)
        result[name] = (stats, outputs, trace, activity)
    return result


def models(ref, vectors):
    data = ref.read_vectors(vectors)
    y, x, oc = CASE
    mask = sum(1 << m for m in range(16) if y + m//4 < 14 and x + m%4 < 14)
    groups = ref.ORDER[SQUARE]
    masks = [sum(1 << m for m in members) for members in groups]
    require(mask == 0x33 and masks == [0x33, 0xcc, 0x3300, 0xcc00], "group order")
    for positions, expected in ((0xffff, 15), (0x3333, 5), (0xff, 3), (0x33, 1),
                                (0x20, 1), (0x400, 8), (0, 0)):
        live = sum(1 << g for g, bits in enumerate(masks) if bits & positions)
        require(live == expected, f"mask {positions:04x}: live vector {live:04b}")
    print(f"MODEL ONLY: case={CASE} mask={mask:04x} tail={list(data['tail'][oc:oc+8])}")
    base = {name: ref.run(data, CASE, name) for name in (LINE, SQUARE)}
    require(base[LINE][1] == base[SQUARE][1], "P7-F mapping disagreement")
    extended = {}
    for name in (SQUARE, SKIP):
        orig, outputs, segments = base[SQUARE]
        stats = dict(orig)
        stats["logical_masked_nonzero8"] = stats.pop("masked_nonzero8")
        stats.update(skipped_loads=0, zeroed_feed_pairs=0, pad_write8=0)
        trace = []
        for seg in segments:
            g, slot = seg["group_id"], seg["slot"]
            empty = not (mask & masks[g])
            zero = name == SKIP and empty
            omit = zero and slot == 0
            row = dict(seg, group_empty=int(empty), skip_payload=int(omit),
                       zeroed_feed_pairs=seg["pair_FEED"] if zero else 0)
            if omit:
                row.update(activation_writes8=0, weight_writes64=0)
            if row["activation_writes8"]:
                gy, gx = divmod(groups[g][0], 4)
                stats["pad_write8"] += 64 * sum(
                    not (0 <= y+gy+dy-1 < 14 and 0 <= x+gx+dx-1 < 14)
                    for dy in range(4) for dx in range(4))
            stats["skipped_loads"] += int(omit)
            stats["zeroed_feed_pairs"] += row["zeroed_feed_pairs"]
            trace.append(row)
        for key in ("activation_writes8", "weight_writes64"):
            stats[key] = sum(s[key] for s in trace)
        stats["act_loads"] = sum(s["activation_writes8"] > 0 for s in trace)
        stats["weight_loads"] = sum(s["weight_writes64"] > 0 for s in trace)
        stats["empty_acks"] = len(trace) - stats["act_loads"]
        require(name != SQUARE or stats["pad_write8"] == orig["pad_write8"], "padding mismatch")
        extended[name] = (stats, outputs, trace)
    triple = {}
    joint = joint_model(ref, data, extended[SKIP], masks, mask)
    for name in (SQUARE, SKIP, JOINT):
        counts, outputs, trace = joint if name == JOINT else extended[name]
        by_group = group_trace(trace, masks, mask, name == JOINT)
        stats = dict(counts, skip_load_en=int(name != SQUARE), skip_compute_en=int(name == JOINT),
                     bypass_groups=sum(g["bypass_compute"] for g in by_group),
                     skipped_segments=64-len(trace),
                     bypass_zero_lanes=sum(g["bypass_zero_lanes"] for g in by_group))
        require(stats["final_int32"] + stats["bypass_zero_lanes"] == 128, "post inputs")
        require(stats["skipped_loads"] == sum(s["skip_payload"] for s in trace)
                + 4*stats["bypass_groups"], "payload accounting")
        require(sum(g["load_cycles"] for g in by_group) == phases(stats)["load_cycles"],
                "group timing sum")
        triple[name] = (stats, outputs, trace, by_group)
    four = g9_models(triple, masks, mask)
    for name, model in [(LINE, base[LINE])] + list(four.items()):
        counts = model[0]
        timing = phases(counts)
        if name not in (JOINT, FULL):
            require(timing == ref.prediction(counts), "G4 timing regression")
        print(f"  {name} writes8={counts['activation_writes8']} pad8={counts['pad_write8']} "
              f"writes64={counts['weight_writes64']} acks={counts['load_acks']} "
              f"empty={counts['empty_acks']} FEED={counts['pair_FEED']} "
              f"pad_feed8={counts['pad_feed8']} prefix={counts['prefix_int32']} "
              f"final={counts['final_int32']} zero_post={counts.get('bypass_zero_lanes', 0)} "
              f"load={timing['load_cycles']} posts={timing['send_post_cycles']} "
              f"reads={counts['sync_int8_reads']} start_to_done={sum(timing.values())} "
              f"start_to_last_read={counts.get('start_to_last_read', 'n/a')}")
    show_deltas("MODEL", {name: phases(model[0]) for name, model in four.items()},
                {name: model[0]["start_to_last_read"] for name, model in four.items()})
    return base, extended, triple, four


def show_deltas(label, measurements, spans=None):
    names = list(measurements)
    pairs = [(names[0], names[1])]
    if JOINT in measurements:
        pairs += [(SKIP, JOINT), (SQUARE, JOINT)]
    if FULL in measurements:
        pairs += [(JOINT, FULL), (SQUARE, FULL)]
    for before, after in pairs:
        a, b = measurements[before], measurements[after]
        duration, reduced = sum(a.values()), sum(b.values())
        require(min(duration, reduced) > 0, "nonpositive duration")
        delta = {key: a[key]-b[key] for key in a}
        compute = delta["start_k_cycles"] + delta["wait_k_cycles"]
        post = delta["send_post_cycles"] + delta["wait_post_cycles"]
        print(f"{label} {before} -> {after}: saved={duration-reduced} "
              f"(LOAD {delta['load_cycles']}, K {compute}, POST {post}), "
              f"{1-reduced/duration:.4%}, {duration/reduced:.6f}x")
        if spans is not None:
            saved = spans[before] - spans[after]
            print(f"    start_to_last_read saved={saved}, read phase saved={saved-(duration-reduced)}")


def rows(path):
    with path.open(encoding="utf-8-sig", newline="") as f:
        reader = csv.DictReader(f)
        fields = reader.fieldnames or []
        require(fields and len(set(fields)) == len(fields), f"{path}: missing/duplicate header")
        result = list(reader)
        require(all(None not in row and None not in row.values() for row in result),
                f"{path}: bad field count")
        return result


def check_sim(ref, folder, prefix, expected):
    is_g9 = FULL in expected
    def by_variant(suffix, length):
        table = rows(folder / f"{prefix}_{suffix}.csv")
        grouped = {name: [] for name in expected}
        for row in table:
            case = tuple(int(row[field]) for field in ("origin_y", "origin_x", "oc_base"))
            require(case == CASE and row["variant"] in expected, f"{suffix}: unexpected {row}")
            grouped[row["variant"]].append(row)
        for name, items in grouped.items():
            want = length if length is not None else len(expected[name][1 if suffix == "readback" else 2])
            require(len(items) == want, f"{suffix} {name}: {len(items)} rows, expected {want}")
        return grouped

    perf = by_variant("tile_perf", 1)
    trace = by_variant("segments", None)
    reads = by_variant("readback", None)
    group_table = by_variant("groups", 4) if JOINT in expected else None
    measurements = {}
    spans = {} if is_g9 else None
    timing_ok = True
    for name, model in expected.items():
        counts, outputs, segments = model[:3]
        row = perf[name][0]
        ref.compare_counts(row, counts, name)
        for i, want in enumerate(segments):
            ref.compare_counts(trace[name][i], want, f"{name} segment {want['segment']}")
        if group_table is not None:
            for g, target in enumerate(model[3]):
                ref.compare_counts(group_table[name][g], target, f"{name} group {g}")
        for i, (m, lane) in enumerate(sorted(outputs)):
            record = reads[name][i]
            target = dict(m=m, lane=lane, value=outputs[m, lane])
            if is_g9:
                target["req_cycle"] = int(row["start_to_done"]) + i + 1
            ref.compare_counts(record, target, f"{name} read {i} (m={m},lane={lane})")
        if is_g9:
            spans[name] = int(row["start_to_last_read"])
            require(spans[name] == int(reads[name][-1]["req_cycle"]),
                    f"{name}: final read address timestamp mismatch")
        predicted = phases(counts)
        actual = {field: int(row[field]) for field in predicted}
        total = int(row["start_to_done"])
        require(total == sum(actual.values()) and min(actual.values()) >= 0,
                f"{name}: phase sum error")
        residual = {key: actual[key]-value for key, value in predicted.items()}
        print(f"{prefix} {name} CSV cycles={total} phase residuals={residual}")
        measurements[name] = actual
        timing_ok &= not any(residual.values())
    show_deltas(prefix + " CSV", measurements, spans)
    require(timing_ok, "REVIEW: timing differs from the specified FSM and G4 driver")
    print(f"{prefix} CSV checks passed. Inspect the RTL assertions and log separately.")


def check_ooc(path):
    records = rows(path)
    metrics = {r["metric"]: r for r in records}
    require(len(metrics) == len(records), "duplicate metric")
    for name in (LINE, SQUARE):
        require(metrics["result"][name] == "PASS" and metrics["fully_routed"][name] == "1",
                f"{name}: OOC incomplete or timing failure")
    for key in ("unconstrained_internal_endpoints", "WNS_ns", "TNS_ns", "WHS_ns", "THS_ns",
                "LUT", "FF", "DSP", "BRAM_tiles"):
        row = metrics[key]
        a, b, delta = (Decimal(row[k]) for k in (LINE, SQUARE, "delta_2x2_minus_1x4"))
        require(b-a == delta, f"{key}: delta mismatch")
        if key in ("unconstrained_internal_endpoints", "TNS_ns", "THS_ns"):
            require(a == b == 0, f"{key} must be zero")
        elif key in ("WNS_ns", "WHS_ns"):
            require(min(a, b) >= 0, f"{key}: negative slack")
        else:
            require(min(a, b) > 0, f"{key}: missing resources")
            if key in ("DSP", "BRAM_tiles") and a != b:
                print(f"REVIEW {key}: {a} vs {b}, inspect mapping")
    print("OOC summary arithmetic OK only. Inspect build parameters, clocks, pulse width, "
          "I/O, routing and reports separately. This does not establish fairness.")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--repo", type=Path, default=BASE, help="Frozen P8G5 repository root")
    cli.add_argument("--g6", type=Path, help="Folder with three p8g6_*.csv files")
    cli.add_argument("--g7", type=Path, help="Folder with three p8g7_*.csv files")
    cli.add_argument("--g8", type=Path, help="Folder with B/C/D p8g8_{tile_perf,segments,groups,readback}.csv")
    cli.add_argument("--g9", type=Path, help="Folder with B/C/D/E p8g9_{tile_perf,segments,groups,readback}.csv")
    cli.add_argument("--ooc", type=Path, help="Path to G6 comparison.csv")
    args = cli.parse_args()
    ref = load_model(args.repo)
    base, extended, triple, four = models(ref, args.repo / "reference" / "p7f_layer3_1")
    if args.g6:
        check_sim(ref, args.g6, "p8g6", base)
    if args.ooc:
        check_ooc(args.ooc)
    if args.g7:
        check_sim(ref, args.g7, "p8g7", extended)
    if args.g8:
        check_sim(ref, args.g8, "p8g8", triple)
    if args.g9:
        check_sim(ref, args.g9, "p8g9", four)


if __name__ == "__main__":
    main()
