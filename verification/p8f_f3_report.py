"""Validate each P8-F network run and compare the two E-tail paths with P8-E."""
import csv
import re
import sys
from pathlib import Path

if not Path(__file__).with_name("check_p8f_followup.py").is_file():
    sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from check_p8f_followup import (BLOCK31, FRONT, FRONT_PARTS, P8E_REV, TAIL, TOTAL, check,
                                mem, network_cycles, p8e_rows, rows, same, scores_by_id)
from p8f_f2_report import check_tiles


# Destination reference, file and frame length in the order exported by the top.
BOUNDARIES = (
    ("Stem", "layer1.0", 200704, "p7k_stem_layer1", "input", 1),
    ("layer1.1", "layer2.0", 200704, "p7l_layer2/layer2_0", "input", 1),
    ("layer2.0", "layer2.1", 100352, "p7l_layer2/layer2_1", "input", 1),
    ("layer2.1", "layer3.0", 100352, "p7m_layer3/layer3_0", "input", 1),
    ("layer3.0", "layer3.1", 50176, "p7m_layer3/layer3_1", "input", 1),
    ("layer3.1", "layer4.0", 50176, "p7n_layer4_head/layer4_0", "input", 1),
    ("layer4.0", "layer4.1", 25088, "p7n_layer4_head/layer4_1", "input", 1),
    ("layer4.1", "GAP/FC", 25088, "p7n_layer4_head/head", "fmap", 2),
)
PATHS = {"net_aa": ("F_AA", "A/A"), "net_cc": ("F_CC", "C/C")}
METRICS = (FRONT, TAIL, TOTAL) + FRONT_PARTS
CYCLES = "p8de_p7o_cycles.csv"
LOGITS = "p8de_p7o_logits.csv"


def baseline(root):
    folder = root / "baselines/p8de-p7o"
    if not folder.is_dir():
        folder = None
    data = p8e_rows(root, folder, CYCLES)
    timing = network_cycles(data, "p8e_cycles", "E_native")
    check(tuple(timing[k] for k in (FRONT, TAIL, TOTAL)) == (365802731, 132810363, 498613094),
          "Unexpected historical P8-E E-path timing")
    golden = mem(root / "reference/p7n_layer4_head/head", "logits", 2000)[:1000]
    old = p8e_rows(root, folder, LOGITS)
    scores_by_id(old, "reference_int32", golden, "P8-E reference vs frame 0")
    scores_by_id(old, "p8e_int32", golden, "P8-E E path vs frame 0")
    source = "baselines/p8de-p7o" if folder else f"{P8E_REV}:reports/p8de-p7o"
    return timing, golden, source


def check_boundaries(ref, path, label, log):
    records = rows(path / "boundaries.csv")
    check(len(records) == len(BOUNDARIES), f"{label}: expected eight live transfers")
    samples = mem(path, "handoffs_hwc", 752640, 8)
    offset, last_start = 0, 0
    edges = []
    for row, (src, dst, count, folder, vector, frames) in zip(records, BOUNDARIES):
        name = f"{label} {src} -> {dst}"
        check((row["source"], row["destination"]) == (src, dst), f"{name}: wrong boundary")
        check(int(row["samples"]) == count and all(int(row[k]) == 0 for k in
              ("duplicates", "missing", "unknown", "errors")), f"{name}: invalid sample counts")
        last, start, gap = (int(row[k]) for k in
                            ("upstream_last_read_cycle", "downstream_first_start_cycle", "gap_cycles"))
        check(last_start < last < start and start-last == gap, f"{name}: invalid timing")
        edge = f"P8-F {label} boundary {src} -> {dst} samples={count} last={last} next={start} gap={gap}"
        check(log.count(edge) == 1, f"{name}: missing or duplicate log entry")
        expected = mem(ref / folder, vector, count*frames, 8)[:count]
        same(samples[offset:offset+count], expected, name)
        offset += count
        last_start = start
        edges.append((last, start))
    check(offset == len(samples), f"{label}: extra HWC data")
    return edges


def check_timing(path, label, log, edges, block_span):
    data = rows(path / "cycles.csv")
    check([r["metric"] for r in data] == list(METRICS), f"{label}: invalid cycle table")
    timing = network_cycles(data, "cycles", label, current=True)
    stamp = rf"P8-F {label} edges_ns stem=(\d+) s30=(\d+) r30=(\d+) s31=(\d+) r31=(\d+) s40=(\d+) last_logit=(\d+)"
    matches = re.findall(stamp, log)
    check(len(matches) == 1, f"{label}: missing absolute edges")
    times = list(map(int, matches[0]))
    check(times[0] > 0 and all((t-times[0]) % 10 == 0 for t in times), f"{label}: clock alignment")
    clocks = [(t-times[0])//10 for t in times]
    check(clocks[1:6] == [edges[3][1], *edges[4], *edges[5]], f"{label}: boundary timing mismatch")
    check([timing[key] for key in FRONT_PARTS] == [b-a for a, b in zip(clocks[:5], clocks[1:6])],
          f"{label}: front timing mismatch")
    check(timing[BLOCK31] == block_span and clocks[5] == timing[FRONT] and
          clocks[-1] == timing[TOTAL] and edges[-1][1] < clocks[-1], f"{label}: network timing mismatch")
    return timing


def verify(root, path, golden, finished=True):
    label, schedule = PATHS[path.name]
    if finished:
        check((path / "exit_code.txt").read_text().strip() == "0", f"{label}: nonzero exit")
    info = dict(line.split("=", 1) for line in (path / "run_info.txt").read_text().splitlines())
    top = "tb_p8f_p7o_full_network_" + path.name[-2:]
    check(info["top"] == top and info["schedule"] == schedule and f"-top {top} " in info["compile"],
          f"{label}: wrong top or schedule")
    check("CAPTURE" not in info["simulate"] and info["simulate"].count("_DATA_DIR=") == 9,
          f"{label}: expected nine reference directories and live inputs")
    log = (path / "sim.log").read_text(encoding="utf-8")
    compile_log = (path / "compile.log").read_text(encoding="utf-8")
    check(not re.search(r"fatal|\b(?:error[-: ]|fail:)", log+compile_log, re.I), f"{label}: VCS error")
    marker = f"PASS: P8-F F3 {label} full network 10896 Tiles, 8 live handoffs, 1000/1000 INT32 logits"
    coverage = f"P8-F {label} coverage tiles=1568+1568+2352+1568+1536+1024+768+512 HWC=752640 GAP=512 FC=125"
    check(log.splitlines().count(marker) == 1 and log.count(coverage) == 1, f"{label}: incomplete coverage")
    check(log.count("FRAME PASS: P7-I frame=0 512 GAP, 125 FC groups") == 2,
          f"{label}: incomplete D/E classification heads")
    ref = root / "reference"
    edges = check_boundaries(ref, path, label, log)
    block, _ = check_tiles(path, schedule)
    out = mem(ref / "p7m_layer3/layer3_1", "output", 100352)
    for i in range(2):
        same(mem(path, f"conv{i+1}_hwc", 50176, 8), out[i*50176:(i+1)*50176], f"{label} conv{i+1}")
    timing = check_timing(path, label, log, edges, block)
    data = rows(path / "logits.csv")
    check(data and list(data[0]) == ["class_id", "reference_int32", "dut_int32"], f"{label}: wrong CSV header")
    scores_by_id(data, "reference_int32", golden, f"{label} reference vs frame 0")
    scores_by_id(data, "dut_int32", golden, f"{label} E path vs frame 0 and E_native")
    top5 = sorted(range(1000), key=lambda i: (-golden[i], i))[:5]
    for r, i in enumerate(top5, 1):
        check(f"TOP{r} P8-D/P8-E class={i} logit={golden[i]}" in log, f"{label}: Top-{r} mismatch")
    print(f"{label} measured {timing[FRONT]} + {timing[TAIL]} = {timing[TOTAL]} cycles")
    return timing, info


def comparison_table(run, source, historical, paths):
    with (run / "network_comparison.csv").open("w", encoding="utf-8", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["path", "source", "revision", "cycles_csv", "logits_csv", *METRICS, "logit_errors"])
        writer.writerow(["E_native", "historical", P8E_REV, f"{source}/{CYCLES}", f"{source}/{LOGITS}",
                         *(historical[k] for k in (FRONT, TAIL, TOTAL)), *(["N/A"]*5), 0])
        for subdir, (timing, info) in paths.items():
            prefix = run.parent.name + "/" + run.name + "/" + subdir
            writer.writerow([PATHS[subdir][0], "current", info["revision"],
                             f"reports/{prefix}/cycles.csv", f"reports/{prefix}/logits.csv",
                             *(timing[k] for k in METRICS), 0])

def comparison_summary(root, run, historical, paths, golden):
    aa, cc = paths["net_aa"][0], paths["net_cc"][0]
    net = historical[TOTAL] - cc[TOTAL]
    reuse = aa[TOTAL] - cc[TOTAL]
    delta = aa[TOTAL] - historical[TOTAL]
    block = aa[BLOCK31] - cc[BLOCK31]
    outside = reuse - block
    check(reuse == net+delta, "Inconsistent network savings")
    tails_match = aa[TAIL] == cc[TAIL] == historical[TAIL]
    outside_equal = all(aa[k] == cc[k] for k in FRONT_PARTS if k != BLOCK31)
    status = "PASS" if tails_match and outside_equal and block == 47185920 else "性能差异待核查"
    f1 = root / "reports/p8f_followup/f1.yr3y0R"
    f2 = root / "reports/p8f_followup/f2.mqmMcA"
    groups = rows(f1 / "block/comparison.csv")
    chain = {r["metric"]: int(r["cycles"]) for r in rows(f2 / "chain/cycles.csv")}
    check([r["group"] for r in groups] == ["A/A", "B/B", "C/C"], "Wrong F1 comparison")
    spans = [int(r["block_cycles"]) for r in groups]
    items = [
        "# P8-F 后续实验汇总", "",
        "## F1 独立残差块 PASS", "",
        "A/A 与 C/C 来自历史实测。B/B 本轮实测与预测相差 0 拍。", "",
        "| 对照 | 起点（拍） | 终点（拍） | 节省（拍） | 降幅 | 加速比 |",
        "|---|---:|---:|---:|---:|---:|",
    ]
    for a, b in ((0, 1), (1, 2), (0, 2)):
        before, after = spans[a], spans[b]
        items.append(f"| {groups[a]['group']} → {groups[b]['group']} | {before:,} | {after:,} | "
                     f"{before-after:,} | {(before-after)/before:.4%} | {before/after:.4f}× |")
    items.extend(["", "[F1 原始报告](../f1.yr3y0R/summary.md)", "",
                  "## F2 串联 PASS", "",
                  "两处交接各 50,176 项，末端 25,088 项逐值一致。", "",
                  "| 区间 | 实测周期（拍） |", "|---|---:|"])
    names = ("layer3.0", "layer3.0 → layer3.1", "layer3.1 C/C", "layer3.1 → layer4.0", "layer4.0")
    for name, key in zip(names, FRONT_PARTS[1:] + ("layer4_0_start_to_last_read",)):
        items.append(f"| {name} | {chain[key]:,} |")
    items.append(f"| 整链 | {chain['layer3_0_start_to_layer4_0_last_read']:,} |")
    items.extend(["", "[F2 原始报告](../f2.mqmMcA/summary.md)", "",
                  "## F3 整网", "", f"功能 PASS，周期对照 {status}。每组验证 10,896 个 Tile、8 处交接、"
                  "752,640 个 INT8 样本及 1,000 个 signed INT32 分类值。", "",
                  "| 路径 | 来源 | 版本 | 前段（拍） | 尾段（拍） | 整网（拍） | 分类错误 |",
                  "|---|---|---|---:|---:|---:|---:|"])
    items.append(f"| E_native | 历史实测 | {P8E_REV[:7]} | {historical[FRONT]:,} | "
                 f"{historical[TAIL]:,} | {historical[TOTAL]:,} | 0 |")
    for subdir, (timing, info) in paths.items():
        items.append(f"| {PATHS[subdir][0]} | 本轮实测 | {info['revision']} | {timing[FRONT]:,} | "
                     f"{timing[TAIL]:,} | {timing[TOTAL]:,} | 0 |")
    items.extend(["", "| 区间 | F_AA（拍） | F_CC（拍） | 差值（拍） |", "|---|---:|---:|---:|"])
    for name, key in zip(("Stem 至 layer3.0 首启", "layer3.0", "交接至 layer3.1", "layer3.1",
                          "交接至 layer4.0", "E 尾段"), FRONT_PARTS + (TAIL,)):
        items.append(f"| {name} | {aa[key]:,} | {cc[key]:,} | {aa[key]-cc[key]:,} |")
    items.extend(["", "| 对照 | 节省（拍） | 降幅 | 加速比 |", "|---|---:|---:|---:|"])
    for name, before, saved in (("E_native → F_CC", historical[TOTAL], net), ("F_AA → F_CC", aa[TOTAL], reuse)):
        items.append(f"| {name} | {saved:,} | {saved/before:.4%} | {before/cc[TOTAL]:.4f}× |")
    items.extend(["", f"F_AA 减 E_native 为 {delta:,} 拍。F_AA 减 F_CC 的整网差值为 {reuse:,} 拍，"
                  f"其中 layer3.1 为 {block:,} 拍，块外为 {outside:,} 拍。历史基线未记录的分段在 CSV 中标记为 N/A。"])
    if status != "PASS":
        items.append("周期差异待核查，以上计算仅列实测差值。")
    order = sorted(range(1000), key=lambda i: (-golden[i], i))[:5]
    items.extend(["", "Top-5 类别与分数 " + "、".join(f"{i}（{golden[i]}）" for i in order), "",
                  "[整网对照](network_comparison.csv)"])
    for subdir, (label, _) in PATHS.items():
        links = [f"[{name}]({subdir}/{file})" for name, file in
                 (("交接", "boundaries.csv"), ("周期", "cycles.csv"), ("分类", "logits.csv"),
                  ("仿真日志", "sim.log"), ("编译日志", "compile.log"))]
        items.append(f"{label} " + " · ".join(links))
    (run / "summary.md").write_text("\n".join(items)+"\n", encoding="utf-8")
    print(f"F3 function PASS. E_native - F_CC={net}, F_AA - F_CC={reuse}, F_AA - E_native={delta}")
    print(f"layer3.1 difference={block}, outside={outside}, tail delta AA/CC="
          f"{aa[TAIL]-historical[TAIL]}/{cc[TAIL]-historical[TAIL]}")
    print("Summary:", run / "summary.md")
    if status != "PASS":
        raise SystemExit("F3 function PASS. REVIEW: timing differs from expected segmentation.")
    print("PASS: P8-F F3 network comparison verified (E_native, F_AA, F_CC)")


def main(root, run, mode):
    history, golden, source = baseline(root)
    if mode in PATHS or mode == "check-aa":
        verify(root, run / ("net_aa" if mode == "check-aa" else mode), golden, finished=mode == "check-aa")
        return
    check(mode == "compare", f"Unsupported mode {mode}")
    paths = {key: verify(root, run / key, golden) for key in PATHS}
    check(paths["net_aa"][1]["revision"] == paths["net_cc"][1]["revision"], "Network revisions differ")
    check(paths["net_aa"][1]["simulate"] == paths["net_cc"][1]["simulate"], "Network inputs differ")
    comparison_table(run, source, history, paths)
    comparison_summary(root, run, history, paths, golden)


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), sys.argv[3])
