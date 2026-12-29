"""Independently verify the C/C chain's live HWC outputs and common-clock timing."""
import re
import sys
from pathlib import Path

if not Path(__file__).with_name("check_p8f_followup.py").is_file():
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from check_p8f_followup import N, check, mem, rows, same, span, tiles


def check_hwc(ref, chain):
    layer30 = ref / "p7m_layer3/layer3_0"
    layer31 = ref / "p7m_layer3/layer3_1"
    layer40 = ref / "p7n_layer4_head/layer4_0"
    n4 = 7*7*512
    out31 = mem(layer31, "output", 2*N)
    upstream = mem(chain, "layer30_hwc", N, 8)
    same(upstream, mem(layer30, "output", 3*N)[2*N:], "layer3.0 final readback")
    same(upstream, mem(layer31, "input", N, 8), "layer3.0 -> layer3.1")
    same(mem(chain, "conv1_hwc", N, 8), out31[:N], "layer3.1 conv1")
    downstream = mem(chain, "conv2_hwc", N, 8)
    same(downstream, out31[N:], "layer3.1 conv2")
    same(downstream, mem(layer40, "input", N, 8), "layer3.1 -> layer4.0")
    same(mem(chain, "layer40_hwc", n4, 8), mem(layer40, "output", 3*n4)[2*n4:], "layer4.0 final")


def check_tiles(chain, group="C/C"):
    check(group in ("A/A", "C/C"), "Unsupported layer3.1 schedule")
    joint = group == "C/C"
    data = rows(chain / "tiles.csv")
    check(len(data) == 1024 and all(r["group"] == group for r in data), f"Expected one {group} block")
    index = tiles(data, group)
    last = -1
    for layer in (1, 2):
        part = data[(layer-1)*512:layer*512]
        for t, row in enumerate(part):
            check(row["layer"] == f"conv{layer}" and int(row["tile"]) == t, "Wrong layer or Tile order")
            start, done, end = (int(row[key]) for key in ("start_cycle", "start_to_done", "last_readback_cycle"))
            check(last < start and 0 < done < end-start, f"Invalid timing for conv{layer} Tile {t}")
            last = end
            for key, expected in (("load_acks", 64), ("empty_acks", 48 if joint else 0),
                                  ("weight_writes64", 9216 if joint else 36864),
                                  ("activation_writes8", 18432 if joint else 36864), ("pair_FEED", 18432),
                                  ("prefix_int32", 384), ("final_int32", 128), ("sync_reads", 128)):
                check(int(row[key]) == expected, f"conv{layer} Tile {t}: wrong {key}")
        counts = [sum(int(r[k]) for r in part) for k in
                  ("valid_reads", "tail_reads", "nonzero_skip", "shortcut_changes", "masked_nonzero8")]
        expected = [N, 15360, 0, 0, 317088] if layer == 1 else [N, 15360, 22213, 13737, 186272]
        if not joint:
            expected[-1] = 0
        check(counts == expected, f"conv{layer} P7-M coverage mismatch {counts}")
    check(int(data[0]["start_cycle"]) == 0, "Expected zero block origin")
    return span(index), sum(int(r["start_to_done"]) for r in data)


def check_timing(chain, block_span, block_sum):
    log = (chain / "sim.log").read_text(encoding="utf-8")
    edges = re.findall(r"P8-F F2 edges_ns s30=(\d+) r30=(\d+) s31=(\d+) r31=(\d+) s40=(\d+) r40=(\d+)", log)
    check(len(edges) == 1, "Expected one set of absolute clock edges")
    times = list(map(int, edges[0]))
    check(times[0] > 0 and all((t-times[0]) % 10 == 0 for t in times), "Invalid 10 ns clock alignment")
    clocks = [(t-times[0])//10 for t in times]
    intervals = [b-a for a, b in zip(clocks, clocks[1:])]
    check(all(v > 0 for v in intervals), "Blocks overlapped or timing was missing")
    check(sum(intervals) == clocks[-1] and intervals[2] == block_span, "Chain timing mismatch")
    names = ("layer3_0_start_to_last_read", "layer3_0_last_read_to_layer3_1_start",
             "layer3_1_start_to_last_read", "layer3_1_last_read_to_layer4_0_start",
             "layer4_0_start_to_last_read", "layer3_0_start_to_layer4_0_last_read",
             "layer3_1_sum_start_to_done")
    metrics = rows(chain / "cycles.csv")
    check([r["metric"] for r in metrics] == list(names), "Incomplete or duplicate timing metrics")
    check([int(r["cycles"]) for r in metrics] == intervals + [clocks[-1], block_sum],
          "Measured CSV does not match absolute timing edges")
    boundaries = rows(chain / "boundaries.csv")
    check(len(boundaries) == 2, "Expected exactly two internal boundaries")
    for i, (src, dst) in enumerate((("layer3.0", "layer3.1"), ("layer3.1", "layer4.0"))):
        row = boundaries[i]
        check((row["source"], row["destination"]) == (src, dst), "Incorrect handoff order")
        fields = ("samples", "duplicates", "missing", "unknown", "errors",
                  "upstream_last_read_cycle", "downstream_first_start_cycle", "gap_cycles")
        check([int(row[k]) for k in fields] ==
              [N, 0, 0, 0, 0, clocks[2*i+1], clocks[2*i+2], intervals[2*i+1]], "Handoff mismatch")
        check(f"P8-F F2 {src} -> {dst} live HWC={N}" in log, "Missing live handoff evidence")
    check("P8-F F2 layer2.1 replay samples=100352" in log and
          "P8-F F2 tiles=1536+1024+768 final_INT8=25088/25088" in log, "Incomplete chain log")
    return intervals


def summarize(repo, run, revision):
    chain = run / "chain"
    check_hwc(repo / "reference", chain)
    block_span, block_sum = check_tiles(chain)
    t30, g1, t31, g2, t40 = check_timing(chain, block_span, block_sum)
    total = t30 + g1 + t31 + g2 + t40
    delta = block_span - 48618479
    sum_delta = block_sum - 48464896
    print(f"F2 C/C block span={block_span} delta={delta} sum_start_to_done={block_sum} delta={sum_delta}")
    if delta or sum_delta:
        print("REVIEW: C/C timing differs from the standalone block. Inspect chain/tiles.csv.")
    text = f"""# P8-F F2 上下游串联

实验版本 `{revision}` · F2 功能 PASS · F3 待运行

从 layer2.1 捕获回放 100,352 个值，随后在同次仿真中依次运行 layer3.0、layer3.1 C/C 和 layer4.0。两处交接均为 50,176 项实际 HWC 读回，全部匹配下游参考。三块共 3,328 个 Tile，末端 25,088 个 INT8 值逐项匹配。

| 区间 | 实测周期（拍） |
|---|---:|
| layer3.0 | {t30:,} |
| layer3.0 → layer3.1 交接 | {g1:,} |
| layer3.1 C/C | {t31:,} |
| layer3.1 → layer4.0 交接 | {g2:,} |
| layer4.0 | {t40:,} |
| 首次启动到末次读回 | {total:,} |

layer3.1 两层的 `start→done` 累计 {block_sum:,} 拍。相对历史独立 C/C，累计周期差为 {sum_delta:,} 拍，首启至末读周期差为 {delta:,} 拍。交接间隔按同一仿真时钟测量，HWC 传递使用零时间循环。

[交接记录](chain/boundaries.csv) · [周期](chain/cycles.csv) · [layer3.1 逐 Tile](chain/tiles.csv) · [仿真日志](chain/sim.log) · [编译日志](chain/compile.log)
"""
    (run / "summary.md").write_text(text, encoding="utf-8")


if __name__ == "__main__":
    summarize(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), sys.argv[3])
