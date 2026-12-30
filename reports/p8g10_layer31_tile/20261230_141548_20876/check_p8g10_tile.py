"""P8-G10 read-only preflight and XSim CSV checks for layer3.1.conv1.
Requires verification/check_p8g2_tile.py and the P7-F vectors in --repo.
No simulation is launched. No result files are created.
"""
import argparse
import csv
import importlib.util
import re
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent / "P8G7"
ORIGINS = {(4, 4): 0xffff, (4, 12): 0x3333, (12, 4): 0x00ff}
CASES = [(y, x, oc) for y, x in ORIGINS for oc in (0, 248)]
B, C, D, E = NAMES = ("reuse_2x2", "reuse_2x2_skip", "reuse_2x2_joint", "reuse_2x2_full_skip")
GIDS = ((0, 1, 4, 5), (2, 3, 6, 7), (8, 9, 12, 13), (10, 11, 14, 15))
BITS = tuple(sum(1 << m for m in slots) for slots in GIDS)
GUARD = {(4, 12): (2, 13), (12, 4): (8, 7)}
IDS = ("origin_y", "origin_x", "oc_base")
HISTORY2 = "reports/p8g2_layer31_tile/20261229_140038"
HISTORY9 = "reports/p8g9_layer31_tile/20261230_002124"


def need(ok, text):
    if not ok:
        raise ValueError(text)


def load_ref(repo):
    path = repo / "verification" / "check_p8g2_tile.py"
    need(path.is_file(), f"Missing {path}. Pass --repo pointing to the P8G7 checkout.")
    spec = importlib.util.spec_from_file_location("g2_fixture", str(path))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    need(mod.ORDER[B] == GIDS and (mod.SIDE, mod.CIN, mod.K, mod.C, mod.LANES) ==
         (14, 256, 576, 64, 8), "Unexpected fixture shape or group order")
    return mod


def geometry(case):
    y, x, _ = case
    mask = sum(1 << m for m in range(16) if y + m//4 < 14 and x + m%4 < 14)
    want = 0x0033 if case == (12, 12, 0) else ORIGINS[y, x]
    need(mask == want, f"{case}: wrong position mask")
    return mask


def make_case(ref, data, case):
    """Start from the P7-F integer oracle. Only actual K events get segment rows."""
    y, x, oc = case
    mask = geometry(case)
    original, golden, dense = ref.run(data, case, B)
    # Count taps by physical position. A masked center has no valid taps.
    pad_feed = []
    for m in range(16):
        row, col = y + m//4, x + m%4
        taps = sum(0 <= row+i < 14 and 0 <= col+j < 14
                   for i in (-1, 0, 1) for j in (-1, 0, 1))
        pad_feed.append(64*(9-(taps if mask & (1 << m) else 0)))
    result = {}
    for name in NAMES:
        skip_load, skip_k, skip_output = name != B, name in (D, E), name == E
        groups, segments = [], []
        emit = pad_write = 0
        for g, bits in enumerate(BITS):
            empty = not (mask & bits)
            drop = skip_output and empty
            direct = skip_k and empty and not drop
            payload = not (skip_load and empty)
            n = 0 if drop or direct else 16
            posts = 0 if drop else 4
            aw, ww = (4096, 2304) if payload else (0, 0)
            if payload:
                gy, gx = divmod(GIDS[g][0], 4)
                pad_write += 256*sum(not (0 <= y+gy+i-1 < 14 and 0 <= x+gx+j-1 < 14)
                                     for i in range(4) for j in range(4))
            if not drop:
                emit |= bits
            if direct:
                for m in GIDS[g]:
                    for lane in range(8):
                        ch = oc+lane
                        zero_post = ref.quant(0, data["biases"][ch], data["multipliers"][ch])
                        need(golden[m, lane] == zero_post == data["tail"][ch],
                             f"{case}: invalid zero bypass m={m}, lane={lane}")
            for row in dense[16*g:16*g+n]:
                r = dict(row, group_empty=int(empty),
                         skip_payload=int(not payload and row["slot"] == 0),
                         zeroed_feed_pairs=0 if payload else 288)
                if not payload:
                    r.update(activation_writes8=0, weight_writes64=0)
                segments.append(r)
            # Each formal origin has a live g0, which gets the one startup bubble.
            groups.append(dict(group_id=g, group_empty=int(empty), bypass_compute=int(direct),
                               load_cycles=aw+ww+2*n+int(g == 0), load_acks=n,
                               activation_writes8=aw, weight_writes64=ww, k_starts=n,
                               pair_req=288*n, pair_FEED=288*n, array_enable_cycles=302*n,
                               sum_writes=n, post_starts=posts, post_writes=posts,
                               bypass_zero_lanes=32 if direct else 0, illegal_activity=0,
                               skip_entire=int(drop), read_reqs=8*posts,
                               bram_reads=8*posts, read_responses=8*posts))
        n = len(segments)
        def total(field):
            return sum(gr[field] for gr in groups)
        p = total("post_writes")
        a = total("activation_writes8")
        w = total("weight_writes64")
        loads = a//1024
        phases = dict(load_cycles=a+w+2*n+1, start_k_cycles=n, wait_k_cycles=303*n,
                      send_post_cycles=p, wait_post_cycles=5*p)
        duration = sum(phases.values())
        reads = []
        for m, lane in sorted(golden):
            if emit & (1 << m):
                reads.append(dict(m=m, lane=lane, value=golden[m, lane],
                                  req_cycle=duration+len(reads)+1))
        valid = sum(bool(mask & (1 << row["m"])) for row in reads)
        counts = dict(conv=1, pipelined_post=1, start_to_done=duration, load_acks=n,
                      act_loads=loads, weight_loads=loads, weight_writes64=w, activation_writes8=a,
                      pad_write8=pad_write, pair_req=288*n, pair_FEED=288*n,
                      pad_feed8=sum(pad_feed[row["m"]] for row in segments),
                      prefix_int32=8*sum(row["ct"] < 3 for row in segments),
                      final_int32=8*sum(row["ct"] == 3 for row in segments),
                      post_values=8*p, sync_int8_reads=len(reads), errors=0, empty_acks=n-loads,
                      valid_reads=valid, tail_reads=len(reads)-valid,
                      logical_masked_nonzero8=original["masked_nonzero8"], skipped_loads=16-loads,
                      zeroed_feed_pairs=sum(s["zeroed_feed_pairs"] for s in segments),
                      skip_load_en=int(skip_load), skip_compute_en=int(skip_k),
                      bypass_groups=total("bypass_compute"), skipped_segments=64-n,
                      bypass_zero_lanes=total("bypass_zero_lanes"), skip_output_en=int(skip_output),
                      skipped_groups=total("skip_entire"), posted_mask=emit, read_mask=emit,
                      start_to_last_read=duration+len(reads), **phases)
        need(emit == (mask if skip_output else 0xffff) and valid == original["valid_reads"],
             f"{case} {name}: address coverage")
        need(total("load_cycles") == phases["load_cycles"] and
             total("read_responses") == len(reads) == counts["post_values"] ==
             counts["final_int32"]+counts["bypass_zero_lanes"] and
             sum(r["activation_writes8"] for r in segments) == a and
             sum(r["weight_writes64"] for r in segments) == w, "Model accounting")
        if name == B:
            for field, value in original.items():
                if field not in IDS and field != "masked_nonzero8":
                    need(counts[field] == value, f"{case}: G2 model mismatch {field}")
        result[case, name] = dict(tile_perf=[counts], segments=segments, groups=groups,
                                  readback=reads)
    return result


def csv_rows(path):
    with path.open(newline="", encoding="utf-8-sig") as f:
        reader = csv.DictReader(f)
        cols = reader.fieldnames or []
        need(cols and len(cols) == len(set(cols)) and all(cols), f"{path}: missing/duplicate header")
        for row in reader:
            need(None not in row and None not in row.values(), f"{path}:{reader.line_num} bad row")
            yield reader.line_num, row


def coordinates(row):
    return tuple(int(row[col]) for col in IDS)


def compare(row, expected, label):
    for key, value in expected.items():
        need(key in row, f"{label}: missing column {key}")
        try:
            actual = int(row[key])
        except ValueError:
            raise ValueError(f"{label}: invalid {key}={row[key]!r}") from None
        need(actual == value, f"{label}: {key}={actual}, expected {value}")


def check_tables(root, prefix, models):
    """Rows are grouped by (y,x,oc,variant), retaining event order within a case."""
    archive2 = prefix == "p8g2"
    kinds = ["tile_perf", "segments", "readback"] if archive2 else [
        "tile_perf", "segments", "groups", "readback"]
    measured = {}
    for kind in kinds:
        path = root / f"{prefix}_{kind}.csv"
        seen = defaultdict(int)
        for line, row in csv_rows(path):
            if archive2 and row["variant"] == "reuse_1x4":
                continue
            key = coordinates(row), row["variant"]
            need(key in models, f"{path.name}:{line}: unexpected {key}")
            index = seen[key]
            items = models[key][kind]
            label = f"{path.name}:{line} {key} event {index}"
            need(index < len(items), f"{label}: extra record")
            want = items[index]
            if archive2:
                if kind == "tile_perf":
                    old_fields = ("conv pipelined_post start_to_done load_acks act_loads weight_loads "
                                  "weight_writes64 activation_writes8 pad_write8 pair_req pair_FEED "
                                  "pad_feed8 prefix_int32 final_int32 post_values sync_int8_reads errors "
                                  "empty_acks load_cycles start_k_cycles wait_k_cycles send_post_cycles "
                                  "wait_post_cycles valid_reads tail_reads").split()
                    want = dict({k: want[k] for k in old_fields},
                                masked_nonzero8=want["logical_masked_nonzero8"])
                elif kind == "segments":
                    want = {k: v for k, v in want.items()
                            if k not in ("group_empty", "skip_payload", "zeroed_feed_pairs")}
                else:
                    want = {k: v for k, v in want.items() if k != "req_cycle"}
            compare(row, want, label)
            if kind == "tile_perf":
                measured[key] = {col: int(row[col]) for col in want}
            seen[key] += 1
        for key, model in models.items():
            need(seen[key] == len(model[kind]),
                 f"{path.name}: {key} has {seen[key]} rows, expected {len(model[kind])}")
        print(f"{prefix} {kind}: {sum(seen.values())} checked")
    return measured


def guard_targets(models):
    expected = {}
    for case in CASES:
        if case[:2] not in GUARD:
            continue
        bad, good = GUARD[case[:2]]
        result = models[case, E]
        words = {(r["m"], r["lane"]): r["value"] for r in result["readback"]}
        lane = 6 if case == (4, 12, 248) else 1
        need((bad, 0) not in words and words.get((good, lane), 0) != 0, f"{case} bad guard addresses")
        expected[case] = dict(written_mask=geometry(case), bad_m=bad, bad_lane=0,
                              bad_accept=0, bad_bram_rd=0, bad_valid=0, bad_lane_valid=0,
                              good_m=good, good_lane=lane, good_accept=1, good_bram_rd=1,
                              good_valid=1, good_lane_valid=1, good_value=words[good, lane],
                              drain_valid=0, drain_lane_valid=0)
    return expected


def check_guard(root, expected):
    path = root / "p8g10_guard.csv"
    seen = set()
    for line, row in csv_rows(path):
        case = coordinates(row)
        need(row["variant"] == E and case in expected and case not in seen,
             f"{path.name}:{line}: unexpected/duplicate {case}")
        compare(row, expected[case], f"{path.name}:{line} {case}")
        seen.add(case)
    need(seen == set(expected), f"Missing guard cases: {set(expected)-seen}")
    print(f"G10 guard: {len(seen)} checked")


def summarize(label, records):
    for case in CASES:
        vals = [records[case, name] for name in NAMES]
        cycles = [v["start_to_done"] for v in vals]
        last = [v["start_to_last_read"] for v in vals]
        print(f"{label} {case} mask={geometry(case):04x} B/C/D/E cycles={cycles} last={last} "
              f"B->E saved={cycles[0]-cycles[3]}, {1-cycles[3]/cycles[0]:.4%}, "
              f"{cycles[0]/cycles[3]:.6f}x")


def check_log(path):
    log = path.read_text(encoding="utf-8-sig", errors="replace")
    need(len(re.findall(r"(?m)^PASS: P8-G10\b", log)) == 1,
         f"{path}: expected one P8-G10 PASS line in this run")
    need(not re.search(r"(?im)^\s*(?:fatal|error|\$fatal)\s*:", log),
         f"{path}: simulator reported an error")
    print("Run log: one P8-G10 PASS marker. Review waveforms and assertions separately.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=ROOT, help="P8G7 or a matching checkout")
    parser.add_argument("--history", action="store_true", help="Check original G2 and G9 archives")
    parser.add_argument("--results", "--g10", type=Path, help="Directory with five p8g10_*.csv files")
    parser.add_argument("--log", type=Path, help="Optional Vivado session log for this run")
    args = parser.parse_args()
    if args.log and not args.results:
        parser.error("--log requires --results")
    ref = load_ref(args.repo)
    data = ref.read_vectors(args.repo / "reference" / "p7f_layer3_1")
    models = {}
    for case in CASES:
        models.update(make_case(ref, data, case))
    guards = guard_targets(models)
    counts = {key: m["tile_perf"][0] for key, m in models.items()}
    summarize("MODEL", counts)
    for case, test in guards.items():
        print(f"MODEL guard {case}: reject m={test['bad_m']}, then "
              f"m={test['good_m']} lane={test['good_lane']} value={test['good_value']}")
    totals = {k: sum(len(m[k]) for m in models.values()) for k in next(iter(models.values()))}
    need(totals == dict(tile_perf=24, segments=1280, groups=96, readback=2816), str(totals))
    print(f"MODEL expected rows {totals}, guard={len(guards)}")
    if args.history:
        check_tables(args.repo / HISTORY2, "p8g2", {k: v for k, v in models.items() if k[1] == B})
        check_tables(args.repo / HISTORY9, "p8g9", make_case(ref, data, (12, 12, 0)))
        print("Historical checks passed: G2 six B cases and G9 corner B/C/D/E.")
    if args.results:
        measured = check_tables(args.results, "p8g10", models)
        check_guard(args.results, guards)
        if args.log:
            check_log(args.log)
        summarize("CSV", measured)
        print("G10 CSV checks passed. RTL sign-off requires the run log and waveform review.")
    else:
        print("Preflight only. No G10 simulation evidence checked.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, csv.Error) as exc:
        print(f"CHECK FAILED: {exc}", file=sys.stderr)
        sys.exit(1)
