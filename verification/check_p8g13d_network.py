#!/usr/bin/env python3
"""P8-G13d network preflight and VCS results audit. Python 3.6+, standard library."""
import argparse
import csv
import hashlib
import re
import sys
from pathlib import Path

import check_p8g13a_conv2_tile as ref
import check_p8g13b_layer31_full as g13b
import check_p8g13c_layer31_block as block

ROOT = Path(__file__).resolve().parents[1]
F3 = "reports/p8f_followup/f3.pi7A8E"
G13C = "reports/p8g13c/p8g13c-layer31-block.f3q4ar"
FILELIST = "verification/p8g13d_network.f"
NEW = ["tb/p8g13a_conv2_fixture.sv", "tb/p8g13b_layer31_conv2_tile_case.sv",
       "tb/tb_p8g13c_layer31_block.sv", "tb/p8g13d_layer31_chain.sv",
       "tb/tb_p8g13d_p7o_full_network.sv"]
EXTRA = ["rtl/fpga_system_top_p8g9_layer31_shape_tile.sv",
         "tb/tb_fpga_system_top_p8f_layer3_1_tile_perf.sv", "tb/p8g11_layer31_tile_case.sv",
         "tb/tb_p8g11_layer31_conv1_full.sv", "verification/run_p8f_followup.sh"]
REF = """p7j_stem 591aab93c0e15522dbee46fe0eb8c5559f844b37762bbc7e15ab030aa51afbcf biases bridge_biases bridge_multipliers bridge_raw bridge_relu bridge_weights multipliers pool raw relu rgb weights
p7k_stem_layer1 06e7b1e335695ebb8cf0aa106587f92c6f4abfb5f61374ed360f40564a797ca1 acc biases input multipliers output weights
p7l_layer2/layer2_0 3efe26a40ae9bb30d5b2c9b280054e887bf6f71f9964da3ac2e66186ef06d784 acc0 acc1 acc2 bias0 bias1 bias2 input mult0 mult1 mult2 output0 output1 output2 prefix2 weight0 weight1 weight2
p7l_layer2/layer2_1 e5b619639dc74981efb1a8fd3071ddc456d1ec16a68df75416f5062bbf70d966 acc biases input multipliers output prefix weights
p7m_layer3/layer3_0 2a18f3abc2698818471e7024d8f5138edcc4803d1dcc29f1dc7f8035bd845d0c acc biases input multipliers output prefix tail weight0 weight1 weight2
p7m_layer3/layer3_1 479f8b03367513295b0e3734d81808330109935ff5394e5ccc3e86a0865776a3 acc biases input multipliers output prefix tail weights
p7n_layer4_head/head 349e0a518b8630460cd544c2d985ae33e294594b216114f69a81847b2d400128 biases fc_acc fmap logits multipliers pooled top5 weights64
p7n_layer4_head/layer4_0 be75c2517b9019325404137cfc4dc0325d6433c62ff4c1620ec53f11020c4bae acc biases input multipliers output prefix tail weight0 weight1 weight2
p7n_layer4_head/layer4_1 88e9709cb0652aa4a089f6d65a394c5e390585188cb716a3921ef3004865334c acc biases input multipliers output prefix tail weights"""
ARGS = ("P7J_STEM", "P7K_LAYER1", "P7L_LAYER20", "P7L_LAYER21", "P7M_LAYER30",
        "P7M_LAYER31", "P7N_HEAD", "P7N_LAYER40", "P7N_LAYER41")
DIRS = [s.split()[0] for s in REF.splitlines()]
EDGES = [
    ("Stem", "layer1.0", 200704, 1, 6985), ("layer1.1", "layer2.0", 200704, 2, 25),
    ("layer2.0", "layer2.1", 100352, 3, 25), ("layer2.1", "layer3.0", 100352, 4, 25),
    ("layer3.0", "layer3.1", 50176, 5, 25), ("layer3.1", "layer4.0", 50176, 7, 25),
    ("layer4.0", "layer4.1", 25088, 8, 25), ("layer4.1", "GAP/FC", 25088, 6, 7)]
METRICS = ("stem_start_to_layer4_0_start", "layer4_0_start_to_last_logit",
           "stem_start_to_last_logit", "stem_start_to_layer3_0_start",
           "layer3_0_start_to_last_read", "layer3_0_last_read_to_layer3_1_start",
           "layer3_1_start_to_last_read", "layer3_1_last_read_to_layer4_0_start")
VAR = {"G_BB": block.B, "G_EE": block.E}
FLAGS = {"G_BB": "000", "G_EE": "111"}
N = 14*14*256


def check(ok, message):
    if not ok:
        raise ValueError(message)


def read(p):
    s = p.read_text(encoding="utf-8-sig")
    check(s.strip(), f"empty file {p}")
    return s


def rows(p, count=None):
    with p.open(encoding="utf-8-sig", newline="") as f:
        data = list(csv.DictReader(f))
    check(data and (count is None or len(data) == count), f"{p}: rows={len(data)}, expected {count}")
    return data


def ints(row, *fields):
    return tuple(int(row[k]) for k in fields)


def mem(p, size, bits):
    words = p.read_bytes().split()
    check(len(words) == size, f"{p}: expected {size} words, got {len(words)}")
    if bits == 8:
        return bytes(int(w, 16) for w in words)
    vals = [int(w, 16) for w in words]
    check(all(0 <= n < 2**bits for n in vals), f"{p}: invalid word width")
    return [n - 2**bits if n >= 2**(bits-1) else n for n in vals]


def fingerprint(root, files, expected, label):
    digest = hashlib.sha256()
    for name in sorted(files):
        content = (root/name).read_bytes().replace(b"\r\n", b"\n")
        digest.update((name+" "+hashlib.sha256(content).hexdigest()+"\n").encode())
    check(digest.hexdigest() == expected, f"{label}: different files vs archived baseline. "
          "Inspect differences before reusing F_CC. Do not edit expected values to force PASS.")


def info(folder):
    return dict(line.split("=", 1) for line in read(folder/"run_info.txt").splitlines() if "=" in line)


def check_inputs(root, f3):
    compiled = []
    for name in ("net_aa", "net_cc"):
        line = info(f3/name)["compile"]
        compiled.append(re.findall(r"/((?:rtl|tb)/[A-Za-z0-9_.-]+\.sv)(?=\s|$)", line))
    src = compiled[0]
    check(src == compiled[1] and len(set(src)) == len(src) == 56, "F3 source order/size mismatch")
    fingerprint(root, [s for s in src if s.startswith("rtl/")],
                "90f3bf800210d6496677b4a6c0533c96d17b56ae85e87adc434f3a316d0e94d5", "38 RTL")
    fingerprint(root, [s for s in src if s.startswith("tb/")],
                "7f02605fe26c0d22450bd7e615b6bb10962211fc629434fd72c9fa19f9207c99", "18 F3 TB")
    fingerprint(root, EXTRA, "205fc0a5fc0cce235f20f07852232fa49ccef7ecdf64d191bdbc8983e5273bb9",
                "G12/G11 driver and F3 launcher")
    for line in REF.splitlines():
        folder, expected, *names = line.split()
        fingerprint(root, [f"reference/{folder}/{n}.mem" for n in names], expected, folder)
    print("OK  F3 reference: 38 RTL + 18 TB + 86 MEM (9 dirs), G12 driver inputs")
    # The F3 sources are retained for fingerprint checks. Only the shared path is compiled.
    removed = {"tb/tb_p8f_layer31_8tiles.sv", "tb/tb_p8f_p7o_full_network.sv"}
    base = [s for s in src if s not in removed]
    sources = [s for s in base if s.startswith("rtl/")] + [EXTRA[0]] + [
        s for s in base if s.startswith("tb/")] + EXTRA[1:3] + NEW
    check(read(root/FILELIST).splitlines() == sources and len(sources) == len(set(sources)) == 62,
          "G13d file list or order differs from the F3/G9 integration")
    check(all((root/s).is_file() and (root/s).stat().st_size for s in sources), "missing network source")
    check(ref.fingerprint(root, ref.RTL) == g13b.RTL_FINGERPRINT, "G9 RTL baseline mismatch")
    for name in ("bb", "ee"):
        check(f"module tb_p8g13d_p7o_full_network_{name};" in read(root/NEW[-1]), "missing top " + name)
    return src, sources


def golden(ref):
    h = bytearray()
    for _, _, size, i, _ in EDGES:
        name = "fmap" if i == 6 else "input"
        h.extend(mem(ref/DIRS[i]/(name+".mem"), size*(2 if i == 6 else 1), 8)[:size])
    values = mem(ref/DIRS[5]/"output.mem", 2*N, 32)
    check(all(-128 <= v <= 127 for v in values), "P7-M expected INT8")
    planes = bytes(v & 255 for v in values)
    check(planes[N:] == mem(ref/DIRS[7]/"input.mem", N, 8), "P7-M to P7-N mismatch")
    scores = mem(ref/DIRS[6]/"logits.mem", 2000, 32)[:1000]
    ranks = sorted(range(1000), key=lambda i: -scores[i])[:5]
    check(ranks == mem(ref/DIRS[6]/"top5.mem", 10, 16)[:5], "P7-N frame 0 top5 mismatch")
    return bytes(h), planes, scores


def coordinate(i):
    return i//128*4, i//32 % 4*4, i % 32*8


def geometry(y, x):
    mask = sum(1 << m for m in range(16) if y+m//4 < 14 and x+m%4 < 14)
    return mask, bin(mask).count("1")*8


def verify_f_tiles(data, label, layer, offset):
    """F3 tiles.csv uses the first conv1 start as epoch for both conv layers."""
    is_aa = label == "F_AA"
    length = 93409 if is_aa else 47329
    prev = offset-21
    check(len(data) == 512, f"{label} {layer} tile count")
    for i, r in enumerate(data):
        k = f"{label} {layer} #{i}"
        y, x, oc = coordinate(i)
        check(r["layer"] == layer and ints(r, "tile", "origin_y", "origin_x", "oc_base") ==
              (i, y, x, oc), k+" coordinate")
        if label.startswith("F_"):
            check(r["group"] == ("A/A" if is_aa else "C/C"), k+" schedule")
        valid = geometry(y, x)[1]
        start = prev+21
        prev = start+length+129
        check(ints(r, "start_cycle", "start_to_done", "last_readback_cycle") ==
              (start, length, prev), k+" timing")
        check(ints(r, "valid_reads", "tail_reads", "sync_reads", "load_acks", "pair_FEED") ==
              (valid, 128-valid, 128, 64, 18432), k+" coverage")
        check(ints(r, "activation_writes8", "weight_writes64") ==
              ((36864, 36864) if is_aa else (18432, 9216)), k+" payload")
    skip = tuple(sum(int(t[a]) for t in data) for a in ("nonzero_skip", "shortcut_changes"))
    check(skip == ((0, 0) if layer == "conv1" else (22213, 13737)), f"{label} {layer} shortcut")
    return prev-offset


def audit_net(folder, label, gold, span, old_edges=None):
    """Check independent raw HWC/score files, the two time bases and actual log edges."""
    hist = label.startswith("F_")
    meta = info(folder)
    short = label[-2:].lower()
    top = ("tb_p8f_p7o_full_network_" if hist else "tb_p8g13d_p7o_full_network_")+short
    sched = "/".join(label[-2:])
    check(meta["top"] == top and meta["schedule"] == sched and "-top "+top in meta["compile"],
          label+" top/schedule")
    if hist:
        check(meta["revision"] == "11923fc+uncommitted", label+" wrong F3 archive")
    else:
        check(meta["flags"] == FLAGS[label] and meta["revision"].strip(), label+" metadata")
    sim = meta["simulate"]
    check("CAPTURE" not in sim and sim.count("_DATA_DIR=") == 9, label+" live inputs")
    for arg, d in zip(ARGS, DIRS):
        hit = re.search(r"\+"+arg+r"_DATA_DIR=(\S+)", sim)
        check(hit and hit[1].rstrip("/").endswith("reference/"+d), label+" "+arg)
    check(read(folder/"exit_code.txt").strip() == "0", label+" nonzero exit")
    log = read(folder/"sim.log")
    comp = read(folder/"compile.log")
    check(not re.search(r"(?im)^\s*(?:(?:\d+\s*)?fatal|error[-:\s]|fail:|\$fatal)", log+"\n"+comp),
          label+" error in log")
    prefix = "P8-F " if hist else "P8-G13d "
    tail = re.findall(r"PERF P8-D/P8-E P7-O (\w+) P8D=\d+ P8E=(\d+)",log)
    tail_model = {"layer4_0_start_to_last_read":60613099,
                  "layer4_0_last_read_to_layer4_1_start":25,
                  "layer4_1_conv1_start_to_last_read":24245739,
                  "layer4_1_conv1_last_read_to_conv2_start":21,
                  "layer4_1_conv2_start_to_last_read":47826411,
                  "layer4_1_start_to_last_read":72072171,
                  "layer4_1_last_read_to_head_start":7,
                  "head_start_to_last_gap_write":25188,
                  "last_gap_write_to_last_logit":99873,
                  "head_start_to_last_logit":125061,
                  "layer4_0_start_to_last_logit":132810363}
    check(len(tail)==11 and {k:int(v) for k,v in tail} == tail_model, label+" D/E tail metrics")
    if "L-2016.06_Full64" not in log:
        print("NOTE  VCS version differs or not logged. Document it and recheck the clock/protocol.")
    marker = "PASS: "+("P8-F F3 " if hist else prefix)+label+" full network 10896 Tiles, 8 live handoffs, 1000/1000 INT32 logits"
    check(log.splitlines().count(marker) == 1, label+" PASS count")
    check(log.count(prefix+label+" coverage tiles=1568+1568+2352+1568+1536+1024+768+512 HWC=752640 GAP=512 FC=125") == 1
          and log.count("FRAME PASS: P7-I frame=0 512 GAP, 125 FC groups") == 2, label+" coverage / D,E heads")
    hwc, planes, scores = gold
    check(mem(folder/"handoffs_hwc.mem", 752640, 8) == hwc, label+" HWC handoffs")
    for i in (1, 2):
        check(mem(folder/f"conv{i}_hwc.mem", N, 8) == planes[(i-1)*N:i*N], label+f" conv{i} HWC")
    score_rows = rows(folder/"logits.csv", 1000)
    by_id = {int(a["class_id"]): ints(a, "reference_int32", "dut_int32") for a in score_rows}
    check(by_id == {i: (s, s) for i, s in enumerate(scores)}, label+" signed INT32 logits")
    edges = []
    for j, (row, (src, dst, count, _, gap)) in enumerate(zip(rows(folder/"boundaries.csv", 8), EDGES)):
        last, start = ints(row, "upstream_last_read_cycle", "downstream_first_start_cycle")
        check((row["source"], row["destination"]) == (src, dst) and
              ints(row, "samples", "duplicates", "missing", "unknown", "errors", "gap_cycles") ==
              (count, 0, 0, 0, 0, gap) and start-last == gap and last > (edges[-1][1] if edges else 0),
              f"{label} boundary {j}: {src} -> {dst}")
        if old_edges:
            shift = span - 48618479 if j >= 5 else 0
            check((last, start) == tuple(n+shift for n in old_edges[j]), f"{label} unexpected shift at {dst}")
        edges.append((last, start))
    pattern = prefix+label+r" edges_ns stem=(\d+) s30=(\d+) r30=(\d+) s31=(\d+) r31=(\d+) s40=(\d+) last_logit=(\d+)"
    stamps = re.findall(pattern, log)
    check(len(stamps) == 1, label+" missing/duplicate edges_ns")
    ns = list(map(int, stamps[0]))
    check(ns[0] > 0 and all((x-ns[0]) % 10 == 0 for x in ns), label+" expected 10 ns")
    t = [(x-ns[0])//10 for x in ns]
    check(t[1:6] == [edges[3][1], *edges[4], *edges[5]] and t[-1] > edges[-1][1], label+" edge mismatch")
    m = {v["metric"]: int(v["cycles"]) for v in rows(folder/"cycles.csv", 8)}
    target = [t[5], t[6]-t[5], t[6]]+[b-a for a,b in zip(t[:5], t[1:6])]
    check(m == dict(zip(METRICS, target)), label+" cycles.csv vs log")
    check(target[1] == 132810363 and target[3:] == [195164387,74884075,25,span,25],
          f"{label} unexpected timing {target}, inspect measured gap and scope")
    print(f"OK  {label} live-transfer records=8 HWC=752640 logits=1000 block={span} network={t[-1]}")
    return t[-1], edges, ns


def history(f3, gold):
    result = {}
    raw = rows(f3/"network_comparison.csv", 3)
    compare = {a["path"]: a for a in raw}
    cc_edges = None
    for lab, c1, block, net in (("F_CC",24309227,48618479,451477354),
                                 ("F_AA",47902187,95804399,498663274)):
        folder = f3/("net_"+lab[-2:].lower())
        data = rows(folder/"tiles.csv", 1024)
        first = verify_f_tiles(data[:512], lab, "conv1", 0)
        second = verify_f_tiles(data[512:], lab, "conv2", first+25)
        check(first == second == c1 and first+25+second == block, lab+" block timing")
        n, edges, _ = audit_net(folder, lab, gold, block, cc_edges)
        check(n == net and ints(compare[lab], METRICS[2], METRICS[6], "logit_errors") ==
              (net, block, 0), lab+" summary")
        if lab == "F_CC":
            cc_edges = edges
        result[lab] = (first, second, block, n)
    return result, cc_edges


def p7m_data():
    folder = ROOT / "reference" / DIRS[5]
    manifest = (folder/"manifest.json").read_bytes().replace(b"\r\n", b"\n")
    check(hashlib.sha256(manifest).hexdigest() ==
          "5fb32237d96fd46cc1a321a4048527793df79b4c6343217e6c6b39ea421d04b4", "P7-M manifest")
    data = {}
    for name, count, bits in (("input", N, 8), ("weights", 2*ref.W, 8), ("biases", 512, 32),
                              ("multipliers", 512, 32), ("prefix", 6*N, 32),
                              ("acc", 2*N, 32), ("output", 2*N, 32), ("tail", 512, 32)):
        values = mem(folder/(name+".mem"), count, bits)
        data[name] = [v if v < 128 else v-256 for v in values] if bits == 8 else values
    upstream = mem(ROOT/"reference"/DIRS[4]/"output.mem", 3*N, 32)
    check(upstream[-N:] == data["input"], "layer3.0 final output vs layer3.1 X")
    return data


def model(data, baseline):
    # The reference uses the P7-M X and both weight planes. M is computed here
    # for checking only. The simulator receives X from layer3.0 and M from conv1.
    mid = block.conv1_reference(data)
    changes = g13b.check_reference(data, mid, expected_residual=(22213, 13737))
    layers = {1: block.predict_conv1(data, block.CASES), 2: g13b.predict(data, mid, changes)}
    sums, expected = {}, {}
    previous = {r["variant"]: r for r in rows(ROOT/G13C/"p8g13c_block_cycles.csv", 2)}
    for layer, forecasts in layers.items():
        sums[layer] = {}
        for name in VAR.values():
            records = [forecasts[name, case][0] for case in block.CASES]
            sums[layer][name] = block.layer_totals(records, layer)
            check(sum(r["logical_masked_nonzero8"] for r in records) == (317088, 186272)[layer-1],
                  f"conv{layer}: masked input count")
            check(sum(r["skipped_groups"] for r in records) == (480 if name == block.E else 0),
                  f"conv{layer}: empty group count")
            check(sums[layer][name]["valid_reads"] == N and sums[layer][name]["tiles"] == 512 and
                  sums[layer][name]["reset_releases"] == 1, f"conv{layer}: coverage")
        check(sum(layers[layer][block.B, case][0]["mask"] == 65535 for case in block.CASES) == 288,
              f"conv{layer}: full region coverage")
        for case in block.CASES:
            b, e = (layers[layer][v, case][0] for v in (block.B, block.E))
            if b["mask"] == 65535:
                check(b["start_to_done"] == e["start_to_done"] and
                      b["start_to_last_read"] == e["start_to_last_read"], f"conv{layer}: full regression")
    for label, name in VAR.items():
        values = block.block_totals(sums, name)
        block.g11.compare_counts(previous[name], values, f"G13c {name} timing baseline")
        span = values["block_first_start_to_last_readback"]
        expected[label] = (values["conv1_span"], values["conv2_span"], span,
                           baseline[-1] - baseline[2] + span)
    print("OK P7-M: masked bytes conv1=317088 conv2=186272; both block timings match G13c")
    return layers, expected


def verify_new(folder, data, layers, gold, old_edges, expected, sources):
    label = {"net_bb": "G_BB", "net_ee": "G_EE"}.get(folder.name)
    check(label, "expected net_bb or net_ee")
    name = VAR[label]
    meta = info(folder)
    compiled = re.findall(r"/((?:rtl|tb)/[A-Za-z0-9_.-]+\.sv)(?=\s|$)", meta["compile"])
    check(compiled == sources, label+" compiled source list")
    check(meta["input"] == "P7-J/P7-K/P7-L/P7-M/P7-N", label+" input provenance")
    check("P7F_" not in meta["simulate"] and "REPLAY" not in meta["simulate"], label+" unexpected input")
    log = read(folder/"sim.log")
    check(log.count(f"P8-G13d {label} live layer3.1 X=50176 M=50176 conv2_input=50176 Y=50176 tiles=1024") == 1,
          label+" live block coverage")
    check(log.count(" measured tiles=512 resets=1 ") == 2 and log.count(" block handoff=25 ") == 1,
          label+" sweep and internal handoff log")
    totals, outputs = {}, {}
    for layer in (1, 2):
        totals[layer], outputs[layer] = block.read_layer(folder, layer, layers[layer], data,
                                                          block.CASES, (name,), "p8g13d_")
        values = bytes(outputs[layer][name][i] & 255 for i in range(N))
        check(values == mem(folder/f"conv{layer}_hwc.mem", N, 8), label+f" conv{layer} export")
    seen = block.check_handoff(folder, outputs[1], layers[2], block.CASES, (name,), "p8g13d_")
    result = block.check_block_times(folder, totals, seen, block.CASES, (name,), "p8g13d_")[name]
    span = result["block_first_start_to_last_readback"]
    total, _, stamps = audit_net(folder, label, gold, span, old_edges)
    measurement = rows(folder/"p8g13d_block_cycles.csv", 1)[0]
    check(ints(measurement, "conv1_first_start_ns", "conv2_last_read_ns") == tuple(stamps[3:5]),
          label+" block timestamps vs network log")
    check(mem(folder/"handoffs_hwc.mem", 752640, 8)[602112:602112+N] == bytes(data["input"]),
          label+" X boundary")
    check(mem(folder/"handoffs_hwc.mem", 752640, 8)[602112+N:602112+2*N] ==
          bytes(outputs[2][name][i] for i in range(N)), label+" Y boundary")
    measured = (result["conv1_span"], result["conv2_span"], span, total)
    check(measured == expected[label], f"{label} measured={measured}, predicted={expected[label]}")
    print(f"OK {label} 25/25/25 cycle handoffs, 1024 layer3.1 Tiles, all block and network records")
    return label, measured


def bundle_list(f3_sources, sources, out):
    files = set(f3_sources + sources + EXTRA + [
        FILELIST, "verification/run_p8g13d_vcs.sh", "verification/check_p8g13d_network.py",
        "verification/check_p8g13c_layer31_block.py", "verification/check_p8g13b_layer31_full.py",
        "verification/check_p8g13a_conv2_tile.py", "verification/check_p8g11_layer31_full.py",
        "verification/check_p8g5_layer31_full.py", "verification/check_p8g2_tile.py",
        "reference/p7m_layer3/layer3_1/manifest.json", G13C+"/p8g13c_block_cycles.csv",
        F3+"/network_comparison.csv"])
    for line in REF.splitlines():
        folder, _, *names = line.split()
        files.update(f"reference/{folder}/{n}.mem" for n in names)
    for name in ("net_aa", "net_cc"):
        files.update(f"{F3}/{name}/{p}" for p in
                     "run_info.txt exit_code.txt sim.log compile.log cycles.csv boundaries.csv logits.csv tiles.csv conv1_hwc.mem conv2_hwc.mem handoffs_hwc.mem".split())
    for path in files:
        check((ROOT/path).is_file() and (ROOT/path).stat().st_size, "missing bundle input "+path)
    with out.open("x", encoding="utf-8", newline="\n") as stream:
        stream.write("\n".join(sorted(files))+"\n")
    print(f"Created {out} with {len(files)} input files")


def compare(table, measured, out):
    report = [["variant", "source", "conv1_cycles", "conv2_cycles", "block31_cycles",
               "network_cycles", "baseline", "saved_vs_base", "reduction_pct", "speedup"]]
    for name in ("F_CC", "G_BB", "G_EE"):
        if name not in table:
            continue
        source = "historical" if name == "F_CC" else ("measured" if name in measured else "prediction")
        base = table["F_CC"][-1]
        net = table[name][-1]
        report.append([name, source, *table[name], "F_CC", base-net,
                       f"{(base-net)*100/base:.6f}", f"{base/net:.6f}"])
        print(f"{source.upper()} {name} conv1={table[name][0]} conv2={table[name][1]} "
              f"block={table[name][2]} network={net}")
    for a,b in (("F_CC","G_BB"), ("G_BB","G_EE"), ("F_CC","G_EE")):
        if a not in table or b not in table:
            continue
        n,m = table[a][-1],table[b][-1]
        status = "MEASURED" if b in measured and (a == "F_CC" or a in measured) else "PREDICTION"
        print(f"{status} {a}->{b} saved={n-m} reduction={100*(n-m)/n:.6f}% speedup={n/m:.6f}x")
    if out:
        with out.open("x", encoding="utf-8", newline="") as stream:
            csv.writer(stream).writerows(report)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--result", action="append", default=[], type=Path, help="one net_bb or net_ee folder")
    parser.add_argument("--results", type=Path, help="parent folder containing net_bb and net_ee")
    parser.add_argument("--csv", type=Path, help="write a new comparison table")
    parser.add_argument("--bundle-list", type=Path, help="write a new VCS input list")
    args = parser.parse_args()
    check(not (args.result and args.results), "use --result or --results")
    f3_sources, sources = check_inputs(ROOT, ROOT/F3)
    gold = golden(ROOT/"reference")
    history_rows, old_edges = history(ROOT/F3, gold)
    data = p7m_data()
    layers, expected = model(data, history_rows["F_CC"])
    if args.bundle_list:
        bundle_list(f3_sources, sources, args.bundle_list)
    print("PASS: P8-G13d preflight (predictions only)")
    folders = [args.results/"net_bb", args.results/"net_ee"] if args.results else args.result
    if not folders:
        compare({"F_CC": history_rows["F_CC"], **expected}, set(), args.csv)
        return
    table, measured = {"F_CC": history_rows["F_CC"]}, set()
    for folder in folders:
        label, result = verify_new(folder.resolve(), data, layers, gold, old_edges, expected, sources)
        check(label not in measured, "duplicate run "+label)
        measured.add(label)
        table[label] = result
    if measured == set(VAR):
        left, right = (next(p for p in folders if p.name == name) for name in ("net_bb", "net_ee"))
        for filename in ("conv1_hwc.mem","conv2_hwc.mem","handoffs_hwc.mem","logits.csv"):
            check((left/filename).read_bytes() == (right/filename).read_bytes(), "B/B vs E/E "+filename)
        check((left/"logits.csv").read_bytes() == (ROOT/F3/"net_cc/logits.csv").read_bytes(),
              "G13d vs F_CC logits")
    compare(table, measured, args.csv)
    print("PASS: P8-G13d VCS network audit " + " ".join(sorted(measured)))


if __name__ == "__main__":
    try:
        main()
    except (OSError, KeyError, ValueError, TypeError, IndexError, csv.Error) as exc:
        print(f"FAIL ({type(exc).__name__}): {exc}", file=sys.stderr)
        sys.exit(1)
