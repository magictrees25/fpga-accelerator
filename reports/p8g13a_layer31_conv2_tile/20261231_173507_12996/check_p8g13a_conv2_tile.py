#!/usr/bin/env python3
"""P8-G13a B/E only. Independent conv2 integer reference and optional XSim CSV audit.

Python 3.6+; no dependencies. The default run is read-only. No RTL simulation
is launched. --prepare only creates a fresh directory of pre-simulation data.
"""
import argparse
import csv
import hashlib
import json
import re
import sys
from pathlib import Path

N, C, W = 14*14*256, 256, 9*256*256
G11 = "reports/p8g11/p8g11-layer31-full.BRKl5w"
F = "reports/p8f_layer31_conv2_block/p8f_layer31_conv2_block.csv"
G12 = "reports/p8g12_layer31_ooc_20261231_140228_31720/comparison.csv"
VARS = {"B": "reuse_2x2", "E": "reuse_2x2_full_skip"}
FLAGS = {"B":"000", "E":"111"}
PASS_MARKER = "PASS: P8-G13a conv2 B/E 16 runs, 576 valid HWC per variant, 6 guards"
POINTS = [(y,x,c) for y,x in ((4,4),(4,12),(12,4),(12,12)) for c in (0,248)]
MASKS = {(4,4):65535, (4,12):0x3333, (12,4):0xff, (12,12):0x33}
MEMBERS = ((0,1,4,5),(2,3,6,7),(8,9,12,13),(10,11,14,15))
KEY = ("variant","origin_y","origin_x","oc_base")
RTL = ["rtl/"+s+".sv" for s in (
    "pkg_accelerator sync_fmap_bram sync_weight_bram conv_activation_bram_shared_p5 "
    "conv_weight_bram_reader_p5_shared k_tile_controller_p2 mac_unit systolic_array_p2 "
    "output_bram requant_branch_p8b fpga_system_top_p8f_layer3_1_position_tile "
    "fpga_system_top_p8f_layer3_1_reuse4_tile fpga_system_top_p8g9_layer31_shape_tile").split()]
TEMPLATES = ["tb/tb_fpga_system_top_p8f_layer3_1_tile_perf.sv",
             "tb/p8g10_layer31_tile_case.sv", "tb/tb_p8g10_layer31_tile_perf.sv",
             "verification/setup_p8g10_layer31_tile.tcl"]
NEW = ["tb/p8g13a_conv2_fixture.sv", "tb/p8g13a_layer31_conv2_tile_case.sv",
       "tb/tb_p8g13a_layer31_conv2_tile.sv","verification/setup_p8g13a_layer31_conv2_tile.tcl"]


def require(cond, msg):
    if not cond:
        raise ValueError(msg)


def rows(path):
    with path.open(encoding="utf-8-sig", newline="") as stream:
        for r in csv.DictReader(stream):
            require(None not in r and None not in r.values(), f"truncated CSV {path}")
            yield r


def fields(r, *names):
    return tuple(int(r[n]) for n in names)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def fingerprint(root, files):
    return sha("".join(p+" "+sha((root/p).read_bytes().replace(b"\r\n",b"\n"))+"\n"
                       for p in sorted(files)).encode())


def sources(root, ready):
    require(fingerprint(root, RTL) == "c68f098114c9e13663a10c05b2f619072d917d754d36157b6bc2b1fdee328b42",
            "13 RTL files differ from P8G12 2738987. Check RTL changes before reusing the baseline.")
    require(fingerprint(root, TEMPLATES) == "73b3ecd287b537ea4cf4c6f219e3340dc952c32ad674674a32e85c50d67a2e7d",
            "G10/P8F templates changed. Keep originals and use new G13a modules.")
    ooc = {r["metric"]:r for r in rows(root/G12)}
    for v in VARS:
        require(ooc["flags"][v] == FLAGS[v] and ooc["result"][v] == "PASS", "G12 flags "+v)
    if ready:
        for name, token in zip(NEW, ("package p8g13a_conv2_fixture","module p8g13a_layer31_conv2_tile_case",
                                     "module tb_p8g13a_layer31_conv2_tile","P8G13A_M_MEM")):
            txt = (root/name).read_text(encoding="utf-8-sig")
            require(token in txt, f"expected {token} in {name}")
        print("OK new file/name check only; compile, elaborate and simulate separately")


def vectors(root):
    d = root/"reference/p7f_layer3_1"
    raw = (d/"manifest.json").read_bytes().replace(b"\r\n",b"\n")
    require(sha(raw) == "58a02df5d165a4b501b937f36557f1d4476aece21dccadc9b8f942f6c082631b",
            "unexpected P7-F manifest (do not use P7-M or another image)")
    mf = json.loads(raw)
    require(mf["shape_hwc"] == [14,14,256] and mf["multiplier_shift"] == 24, "geometry/shift")
    result = {}
    for k, n, bits in (("input",N,8),("weights",2*W,8),("biases",2*C,32),
                       ("multipliers",2*C,32),("prefix",6*N,32),("acc",2*N,32),
                       ("output",2*N,32),("tail",2*C,32)):
        name = k+".mem"
        meta = mf["files"][name]
        lf = (d/name).read_bytes().replace(b"\r\n",b"\n")
        require(meta["sha256"] in (sha(lf),sha(lf.replace(b"\n",b"\r\n"))), name+" sha256")
        words = lf.split()
        require(meta["bits"] == bits and len(words) == n == meta["elements"], name+" size")
        high = 1 << (bits-1)
        result[k] = [(int(w,16)^high)-high for w in words]
    return result


def hwc(y,x,c,m,lane):
    yy,xx = y+m//4,x+m%4
    if yy >= 14 or xx >= 14:
        return None
    return (yy*14+xx)*C+c+lane


def recover_mid(folder, ref):
    """Consume only G11 E output records. Reference is checked, never substituted."""
    v = VARS["E"]
    counts = [r for r in rows(folder/"p8g11_layer_cycles.csv") if r["variant"] == v]
    require(len(counts)==1 and fields(counts[0],"tiles","reset_releases","valid_reads","tail_reads",
        "first_start_to_last_readback") == (512,1,N,0,17811691), "G11 E provenance")
    mid = [None]*N
    for r in rows(folder/"p8g11_readback.csv"):
        if r["variant"] != v:
            continue
        y,x,c,m,lane,value = fields(r,"origin_y","origin_x","oc_base","m","lane","value")
        require(y in range(0,14,4) and x in range(0,14,4) and c in range(0,C,8) and
                m in range(16) and lane in range(8), "G11 coordinate")
        i = hwc(y,x,c,m,lane)
        require(i is not None and mid[i] is None and value == ref[i] and -128<=value<=127,
                f"G11 E bad/duplicate HWC {i}")
        mid[i] = value
    require(None not in mid, "G11 E missing HWC values")
    return mid


def q24(product):
    magnitude = (abs(product)+(1<<23)) >> 24
    return -magnitude if product < 0 else magnitude


def relu(q):
    return max(0,min(q,127))


def chain_sums(mid, weights, yy, xx, oc):
    """3x3 HWC cross-correlation. Accumulate one group of 64 input channels at a time."""
    total = 0
    out = []
    for ct in range(4):
        for tap in range(9):
            y,x = yy+tap//3-1,xx+tap%3-1
            if not (0<=y<14 and 0<=x<14):
                continue
            a = (y*14+x)*C+64*ct
            w = W+(tap*C+64*ct)*C+oc
            for ci in range(64):
                total += mid[a+ci]*weights[w+ci*C]
        out.append(total)
    return out


def check_data(d, mid, fpath):
    # C/C is the archived P8-F 1x4 reference only, never a G13a DUT variant.
    frows = {}
    for r in rows(fpath):
        if r["group"] == "C/C" and r["layer"] == "conv2":
            key = fields(r,"origin_y","origin_x","oc_base")
            require(key not in frows,"duplicate F CC "+str(key))
            frows[key] = r
    require(len(frows)==512, "F C/C block history must contain all 512 conv2 tiles")
    # Verify every conv2 post value, including the nonzero tail values.
    all_nonzero = all_changed = 0
    for i in range(N):
        oc = i%C
        v = q24((d["acc"][N+i]+d["biases"][C+oc])*d["multipliers"][C+oc])
        x = d["input"][i]
        val = relu(v+x)
        require(val==d["output"][N+i], f"full conv2 post mismatch HWC={i}")
        all_nonzero += x!=0
        all_changed += val!=relu(v)
    require((all_nonzero,all_changed)==(22182,13728), "unexpected P7-F residual signature")
    for oc in range(C):
        require(relu(q24(d["biases"][C+oc]*d["multipliers"][C+oc]))==d["tail"][C+oc],
                f"tail channel {oc}")
    lanes, stats, guards = {},{},{}
    for p in POINTS:
        y,x,c = p
        nz = changed = wrong = 0
        mask = MASKS[y,x]
        for m in range(16):
            for lane in range(8):
                i = hwc(*p,m,lane)
                require(bool(mask & (1<<m))==(i is not None), "mask")
                oc = c+lane
                b,mu = d["biases"][C+oc],d["multipliers"][C+oc]
                if i is not None:
                    sums = chain_sums(mid,d["weights"],y+m//4,x+m%4,oc)
                    expected = [d["prefix"][(3+t)*N+i] for t in range(3)]+[d["acc"][N+i]]
                    require(sums==expected, f"prefix/acc mismatch {p} m={m} lane={lane}")
                    skip = d["input"][i]
                    target = d["output"][N+i]
                else:
                    sums = [0]*4
                    skip = 0
                    target = d["tail"][C+oc]
                v = q24((sums[3]+b)*mu)
                without = relu(v)
                require(relu(v+skip)==target, "shortcut calculation")
                nz += skip!=0
                changed += without!=target
                if i is not None:
                    wrong += relu(v+mid[i])!=target
                lanes[p,m,lane] = dict(valid=int(i is not None),hwc=-1 if i is None else i,
                       prefix64=sums[0],prefix128=sums[1],prefix192=sums[2],acc=sums[3],
                       bias=b,multiplier=mu,rounded=v,skip=skip,without_skip=without,value=target)
        r = frows[p]
        require(fields(r,"tile","start_to_done","activation_writes8","weight_writes64",
                       "nonzero_skip","shortcut_changes","valid_reads","tail_reads") ==
                ((y//4*4+x//4)*32+c//8,47329,18432,9216,nz,changed,bin(mask).count("1")*8,
                 128-bin(mask).count("1")*8),f"P8-F C/C row {p}")
        require(nz>0 and changed>0 and wrong>0,f"weak residual coverage {p}")
        stats[p] = nz,changed,wrong,int(r["masked_nonzero8"])
        if mask!=65535:
            bad = next(m for m in range(16) if not mask & (1<<m))
            # Prefer the last live group to probe restoration after skipped groups.
            good = next((m,l) for m in reversed(range(16)) for l in range(8)
                        if mask & (1<<m) and lanes[p,m,l]["value"] != lanes[p,m,l]["without_skip"])
            guards[p] = bad,good[0],good[1],lanes[p,good[0],good[1]]["value"]
    return lanes,stats,guards


def predict(stats):
    """No cycle from a new DUT run is used to build this model."""
    perf, groups, segments = {},{},{}
    for p in POINTS:
        y,x,c = p
        mask = MASKS[y,x]
        valid = bin(mask).count("1")*8
        for code,var in VARS.items():
            key = (var,)+p
            active_groups = padload = padfeed = 0
            for g, members in enumerate(MEMBERS):
                nvalid = sum((mask>>m)&1 for m in members)
                require(nvalid in (0,4), "unexpected partially valid group")
                empty = not nvalid
                # B runs every group. E omits all stages of each empty group.
                active = int(code=="B" or not empty)
                active_groups += active
                gy,gx = y+2*(g//2),x+2*(g%2)
                padload += active*C*sum(not (0<=gy+i-1<14 and 0<=gx+j-1<14)
                                     for i in range(4) for j in range(4))
                padfeed += active*C*sum(empty or not (0<=y+m//4+i-1<14 and 0<=x+m%4+j-1<14)
                                     for m in members for i in range(3) for j in range(3))
                groups[key+(g,)] = dict(group_empty=int(empty),bypass_compute=0,
                    load_cycles=6432*active+int(g==0),load_acks=16*active,
                    activation_writes8=4096*active,weight_writes64=2304*active,k_starts=16*active,
                    pair_req=4608*active,pair_FEED=4608*active,array_enable_cycles=4832*active,
                    sum_writes=16*active,post_starts=4*active,post_writes=4*active,
                    bypass_zero_lanes=0,illegal_activity=0,skip_entire=1-active,
                    read_reqs=32*active,bram_reads=32*active,read_responses=32*active)
                if active:
                    for ct in range(4):
                        for slot,m in enumerate(members):
                            write = int(slot==0)
                            segments[key+(16*g+4*ct+slot,)] = dict(group_id=g,ct=ct,slot=slot,m=m,
                                activation_writes8=1024*write, weight_writes64=576*write,
                                pair_FEED=288,group_empty=int(empty),
                                skip_payload=0,zeroed_feed_pairs=0)
            n = active_groups
            loadtime = 1+6432*n
            elapsed = loadtime+304*16*n+24*n
            reads = 32*n
            a,b,e = map(int, FLAGS[code])
            written = mask if e else 65535
            nz, changed, _, masked = stats[p]
            perf[key] = dict(conv=2,pipelined_post=1,start_to_done=elapsed,load_acks=16*n,
                act_loads=4*n,weight_loads=4*n,weight_writes64=2304*n,
                activation_writes8=4096*n,pad_write8=padload,pair_req=4608*n,
                pair_FEED=4608*n,pad_feed8=padfeed,prefix_int32=96*n,final_int32=32*n,
                post_values=reads,sync_int8_reads=reads,errors=0,empty_acks=12*n,
                load_cycles=loadtime,start_k_cycles=16*n,wait_k_cycles=303*16*n,
                send_post_cycles=4*n,wait_post_cycles=20*n,valid_reads=valid,
                tail_reads=reads-valid,logical_masked_nonzero8=masked,skipped_loads=4*(4-n),
                zeroed_feed_pairs=0,skip_load_en=a,skip_compute_en=b,
                bypass_groups=0,skipped_segments=(4-n)*16,
                bypass_zero_lanes=0,skip_output_en=e,skipped_groups=4-n,
                posted_mask=written,read_mask=written,start_to_last_read=elapsed+reads,
                nonzero_skip=nz,shortcut_changes=changed,skip_preloads=16)
    return perf,groups,segments


def compare_row(r, expected, where):
    for k,v in expected.items():
        require(k in r and int(r[k])==v,f"{where} {k}: got {r.get(k)}, expected {v}")


def check_model(folder, perf):
    # G11 used different values (conv1) and a different first read (+2 instead of +1).
    ignore = {"conv","logical_masked_nonzero8","start_to_last_read",
              "nonzero_skip","shortcut_changes","skip_preloads"}
    seen = set()
    for r in rows(folder/"p8g11_tile_perf.csv"):
        key = (r["variant"],)+fields(r,*KEY[1:])
        if key not in perf:
            continue
        require(key not in seen, "duplicate G11 point")
        seen.add(key)
        compare_row(r,{k:v for k,v in perf[key].items() if k not in ignore},f"G11 {key}")
        require(int(r["start_to_last_read"])==perf[key]["start_to_last_read"]+1,
                f"G11 host timing {key}")
    require(seen==set(perf),"missing G11 timing samples")


def guard_rows(guards):
    expected = {}
    for p,(bad,good,lane,val) in guards.items():
        expected[(VARS["E"],)+p] = dict(written_mask=MASKS[p[:2]],bad_m=bad,bad_lane=0,
            bad_accept=0,bad_bram_rd=0,bad_valid=0,bad_lane_valid=0,good_m=good,good_lane=lane,
            good_accept=1,good_bram_rd=1,good_valid=1,good_lane_valid=1,good_value=val,
            drain_valid=0,drain_lane_valid=0)
    return expected


def records(lanes,perf):
    post,reads = {},{}
    for k,t in perf.items():
        order = 0
        for m in range(16):
            if (t["posted_mask"]>>m)&1:
                for lane in range(8):
                    a = lanes[k[1:],m,lane]
                    post[k+(m,lane)] = dict(in_acc=a["acc"],in_bias=a["bias"],
                        in_multiplier=a["multiplier"],in_skip=a["skip"],residual_en=1,relu_en=1)
                    order += 1
                    reads[k+(m,lane)] = dict(value=a["value"],req_cycle=t["start_to_done"]+order)
    return post,reads


def dump(path, keys, records):
    cols = list(next(iter(records.values())))
    with path.open("x",encoding="utf-8",newline="") as f:
        w = csv.writer(f)
        w.writerow(list(keys)+cols)
        for k,r in records.items():
            w.writerow(list(k)+[r[c] for c in cols])


def prepare(out,mid,lanes,perf,guard):
    out.mkdir(parents=True,exist_ok=False)
    with (out/"conv1_from_g11_e.mem").open("x",encoding="ascii",newline="\n") as f:
        f.writelines(f"{v&255:02x}\n" for v in mid)
    dump(out/"predicted_tiles.csv",KEY,perf)
    dump(out/"guard_plan.csv",KEY,guard)
    dump(out/"lane_oracle.csv",KEY[1:]+("m","lane"),{p+(m,l):v for (p,m,l),v in lanes.items()})
    print("CREATED",out,"(only conv1_from_g11_e.mem is an activation input)")


def audit(folder,tables):
    for name,extra,expected in tables:
        seen = set()
        for row in rows(folder/("p8g13a_"+name+".csv")):
            require(row["variant"] in VARS.values(),
                    f"{name}: G13a accepts B/E only, got {row['variant']}")
            key = (row["variant"],)+fields(row,*(KEY[1:]+extra))
            require(key in expected and key not in seen,f"{name} unexpected or duplicate {key}")
            seen.add(key)
            compare_row(row,expected[key],f"{name} {key}")
        require(len(seen)==len(expected),f"{name}: {len(seen)}/{len(expected)} rows")
        print("OK",name,len(seen))
    log = (folder/"vivado_xsim.log").read_text(encoding="utf-8",errors="replace")
    passes = [x.strip() for x in log.splitlines() if x.strip().startswith("PASS: P8-G13a")]
    require(passes==[PASS_MARKER], "expected exactly one XSim marker: "+PASS_MARKER)
    require(not re.search(r"(?im)^\s*(?:fatal:|error:|critical warning:|fail:|\$fatal)",log),
            "simulator log contains an error or critical warning")
    print("PASS G13a XSim records verified. Review waveform and data provenance separately.")


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("root",type=Path,help="P8G12 or derivative P8G13a worktree")
    ap.add_argument("--prepare",type=Path,metavar="NEW_DIR",help="create stimulus and review data")
    ap.add_argument("--ready",action="store_true",help="also check new TB/Tcl file names and tokens")
    ap.add_argument("--results",type=Path,metavar="RUN_DIR",help="validate G13a CSV files and session log")
    args = ap.parse_args()
    root = args.root.resolve()
    sources(root,args.ready)
    d = vectors(root)
    mid = recover_mid(root/G11,d["output"][:N])
    print("OK P8G12 RTL, templates, G12 B/E flags, P7-F MEM and 50176 real G11 E conv1 outputs")
    lanes,stats,guards = check_data(d,mid,root/F)
    perf,groups,segments = predict(stats)
    check_model(root/G11,perf)
    guard = guard_rows(guards)
    post,reads = records(lanes,perf)
    tables = (("tile_perf",(),perf),("groups",("group_id",),groups),("segments",("segment",),segments),
              ("post_inputs",("m","lane"),post),("readback",("m","lane"),reads),("guard",(),guard))
    # Counts include B tail positions, but E may only post/read the 576 valid lanes.
    for code,counts in (("B",(8,32,512,1024,1024,0)),("E",(8,32,288,576,576,6))):
        actual = tuple(sum(k[0]==VARS[code] for k in table) for _,_,table in tables)
        require(actual==counts, f"{code} model coverage {actual} != {counts}")
        require(sum(r["valid_reads"] for k,r in perf.items() if k[0]==VARS[code])==576,
                f"{code} valid lane count")
    print("B/E model:", " ".join(f"{name}={len(table)}" for name,_,table in tables))
    print("point(y,x,oc)   skip!=0  changed  wrong_M  B/E predicted cycles")
    for p in POINTS:
        times = [perf[(VARS[code],)+p]["start_to_done"] for code in ("B","E")]
        print(p,*stats[p][:3],times)
    for p,row in guards.items():
        print("guard",p,"bad_m,good_m,lane,value",row)
    print("OK selected HWC=576 nonzero_skip={} shortcut_changes={} wrong_M_differences={}".format(
        *(sum(r[i] for r in stats.values()) for i in range(3))))
    print("PASS preflight only: integer reference + historical checks. No G13a simulation launched.")
    if args.prepare:
        prepare(args.prepare,mid,lanes,perf,guard)
    if args.results:
        audit(args.results,tables)
    return 0


if __name__=="__main__":
    try:
        sys.exit(main())
    except (OSError,ValueError,TypeError,IndexError,KeyError,csv.Error,StopIteration) as exc:
        print(f"FAIL {type(exc).__name__}: {exc}",file=sys.stderr)
        sys.exit(1)
