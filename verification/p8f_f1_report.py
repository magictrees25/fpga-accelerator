"""Validate the standalone B/B readbacks and compare with the two archived runs."""
import csv
import sys
from pathlib import Path

# The original checker sits next to the worktree, and inside verification/ in the bundle.
if not Path(__file__).with_name("check_p8f_followup.py").is_file():
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from check_p8f_followup import N, check, history, mem, rows, same, span, tiles


def write_csv(path, header, data):
    with path.open("w", encoding="utf-8", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(header)
        writer.writerows(data)


def totals(index):
    return tuple(sum(int(row[key]) for row in index.values())
                 for key in ("start_to_done", "weight_writes64", "activation_writes8"))


def check_outputs(repo, block, data, columns):
    check(len(data) == 1024 and all(row["group"] == "B/B" for row in data),
          "Only 1024 B/B Tiles are expected")
    check(list(data[0]) == columns + ["load_acks"], "B/B Tile CSV schema mismatch")
    check(all(None not in row and all(value is not None for value in row.values()) for row in data),
          "Truncated or extra CSV fields")
    index = tiles(data, "B/B")
    reference = mem(repo / "reference/p7f_layer3_1", "output", 2*N)
    layers = []
    last = -1
    for layer in (1, 2):
        subset = {k: v for k, v in index.items() if k[0] == f"conv{layer}"}
        for tile, row in enumerate(data[512*(layer-1):512*layer]):
            check(row["layer"] == f"conv{layer}" and int(row["tile"]) == tile,
                  f"conv{layer}: invalid Tile order at {tile}")
            start, done, end = (int(row[k]) for k in ("start_cycle", "start_to_done", "last_readback_cycle"))
            check(last < start and 0 < done < end-start, f"conv{layer} tile {tile}: invalid timing")
            last = end
            for key, expected in (("load_acks", 64), ("empty_acks", 0), ("masked_nonzero8", 0),
                                  ("weight_writes64", 9216), ("activation_writes8", 36864),
                                  ("pair_FEED", 18432), ("prefix_int32", 384), ("final_int32", 128),
                                  ("sync_reads", 128)):
                check(int(row[key]) == expected, f"conv{layer} tile {tile}: invalid {key}")
        counts = [sum(int(row[key]) for row in subset.values())
                  for key in ("valid_reads", "tail_reads", "nonzero_skip", "shortcut_changes")]
        check(counts == [N, 15360, 22182 if layer == 2 else 0, 13728 if layer == 2 else 0],
              f"conv{layer}: invalid coverage {counts}")
        actual = mem(block, f"conv{layer}_hwc", N, 8)
        same(actual, reference[(layer-1)*N:layer*N], f"B/B conv{layer} HWC vs P7-F")
        layers.append(subset)
    check(int(data[0]["start_cycle"]) == 0, "B/B block time origin must be zero")
    return index, layers


def summarize(repo, run, revision):
    block = run / "block"
    left_path = "reports/p8f_layer31_block/p8f_layer31_block.csv"
    right_path = "reports/p8f_layer31_conv2_block/p8f_layer31_conv2_block.csv"
    left, right = rows(repo / left_path), rows(repo / right_path)
    data = rows(block / "tiles.csv")
    bb, layers = check_outputs(repo, block, data, list(right[0]))
    aa, cc = tiles(left, "A"), tiles(right, "C/C")
    prediction = span(tiles(left, "B")) + span(tiles(right, "C/B")) - span(tiles(left, "C"))
    measured = span(bb)
    gap = int(data[512]["start_cycle"]) - int(data[511]["last_readback_cycle"])
    check(span(layers[0])+gap+span(layers[1]) == measured, "Block timing decomposition failed")
    cycle_rows = []
    for number, layer in enumerate(layers, 1):
        duration, weights, activations = totals(layer)
        cycle_rows.extend([
            (f"conv{number}_sum_start_to_done", duration, weights, activations),
            (f"conv{number}_first_start_to_last_readback", span(layer), "", ""),
        ])
    cycle_rows.extend([
        ("conv1_last_readback_to_conv2_first_start", gap, "", ""),
        ("block_sum_start_to_done", *totals(bb)),
        ("block_first_start_to_last_readback", measured, "", ""),
        ("block_prediction_only", prediction, "", ""),
        ("measured_minus_prediction", measured-prediction, "", ""),
    ])
    write_csv(block / "cycles.csv", ("metric", "cycles", "weight_writes64", "activation_writes8"), cycle_rows)
    comparisons = []
    for name, source, rev, path, group, index in (
            ("A/A", "historical", "51015dc", left_path, "A", aa),
            ("B/B", "current", revision, (block / "tiles.csv").relative_to(repo).as_posix(), "B/B", bb),
            ("C/C", "historical", "11923fc", right_path, "C/C", cc)):
        _, weights, activations = totals(index)
        comparisons.append((name, source, rev, path, group, span(index), weights, activations))
    write_csv(block / "comparison.csv",
              ("group", "source", "revision", "source_csv", "source_group", "block_cycles",
               "weight_writes64", "activation_writes8"), comparisons)

    # The supplied checker compares all shared fields and layer-relative timestamps.
    # Keep the measurements for diagnosis if functional coverage passed but timing differs.
    issue = None
    try:
        history(repo, block / "tiles.csv")
    except ValueError as exc:
        issue = exc
    status = "功能通过，性能差异待解释" if issue else "PASS"
    lines = [
        "# P8-F 后续实验",
        "",
        f"F1 B/B  {status} · F2 上下游串联  待运行 · F3 F_AA、F_CC  待运行",
        "",
        "## F1 整块对照",
        "",
        "本轮只运行 B/B。两层各 50,176 项 HWC 实际读回均与 P7-F 参考一致。",
        "整块计时从 conv1 首次启动到 conv2 末次同步读回。",
        "",
        "| 组合 | 来源 | 版本 | 原始组名 | 整块周期（拍） | 权重写入（64 位字） | 激活写入（字节） |",
        "|---|---|---|---|---:|---:|---:|",
    ]
    for name, source, rev, path, group, cycles, weights, activations in comparisons:
        href = "block/tiles.csv" if source == "current" else "../../" + path[len("reports/"):]
        label = "本轮实测" if source == "current" else "历史实测"
        lines.append(f"| {name} | [{label}]({href}) | {rev} | {group} | {cycles:,} | {weights:,} | {activations:,} |")
    lines.extend(["", f"B/B 预测 {prediction:,} 拍，实测 {measured:,} 拍，实测减预测为 {measured-prediction:,} 拍。",
                  "", "| 对照 | 节省（拍） | 降幅 | 加速比 |", "|---|---:|---:|---:|"])
    for label, before, after in (("A/A → B/B", span(aa), measured), ("B/B → C/C", measured, span(cc)),
                                 ("A/A → C/C", span(aa), span(cc))):
        lines.append(f"| {label} | {before-after:,} | {(before-after)/before:.4%} | {before/after:.4f}× |")
    lines.extend(["", "写入量按 Tile 端口统计。A/A → B/B 主要减少权重写入，B/B → C/C 进一步减少激活写入。",
                  "", "[仿真日志](block/sim.log) · [编译日志](block/compile.log) · [周期](block/cycles.csv) · "
                  "[汇总](block/comparison.csv) · [conv1 HWC](block/conv1_hwc.mem) · [conv2 HWC](block/conv2_hwc.mem)"])
    if issue:
        lines.extend(["", str(issue)])
    (run / "summary.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    if issue:
        raise SystemExit(f"{status} - {issue}")


if __name__ == "__main__":
    summarize(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), sys.argv[3])
