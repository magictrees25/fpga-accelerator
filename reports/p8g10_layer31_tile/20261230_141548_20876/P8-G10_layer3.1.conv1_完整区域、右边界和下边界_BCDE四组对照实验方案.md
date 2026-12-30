# P8-G10 实验方案｜layer3.1.conv1 完整区域、右边界、下边界 B/C/D/E 对照

**交给执行窗口**　从 P8G7 工作树中的 G9 正式实现出发，保留同一份可综合 RTL，将右下角单点测试改成 3 个空间原点 × 2 个输出通道组 × 4 个变体。完成 24 次独立 Tile 仿真、4 次计时外读保护测试、逐值复核和报告。不要把预测值写入实测表。实验完成后停在 G10。

[配套 Python 预检与结果复核脚本](check_p8g10_tile.py) · [G6～G9 报告](P8G7/reports/P8G6_G7_G8_G9_实验报告.md) · [G2 原始性能表](P8G7/reports/p8g2_layer31_tile/20261229_140038/p8g2_tile_perf.csv)

## 1. 这轮要回答什么

| 测试点 | 需要证明的结论 | 最容易漏掉的错误 |
|---|---|---|
| 完整区域 | 没有空组时，B/C/D/E 数值和周期一致，优化没有增加调度拍数 | 沿用右下角断言，强求 C 必须出现送零 FEED |
| **右边界** | **E 能从 g0 跳到 g2，再正常装载、计算、写回。D 能在 g1 送零后回到 g2 的正常计算** | 首个空组后提前 done、g2 被重编号为 g1、沿用旧部分和或继续送零 |
| 下边界 | 有效 g0、g1 正常执行，E 在 g1 最后一笔写回后结束 | 把下边界误当右边界，或错误拒绝有效地址 m=2 |

G9 已验证 `(12,12,0)` 下 g0 有效、其余三组全空的情况。本轮沿用 G2 的原点和首末输出通道组，使 B 可以对照已有数据。G9 只做归档回归，不重跑右下角。当前四类几何情形中，G10 重点补齐另外三类。本轮不做整层、整网、新优化和 OOC。后续 G11 再验证 512 个 Tile 的整层收益，G12 再比较新增控制的硬件代价。

### 1.1 固定条件

- 基线工作树 `D:/resnetcnn/experiments/p8g_tile/P8G7`，编写时提交 `7b89ce4`。目录名为 P8G7，内部已经包含 G9。以下工程内路径均从该根目录算起。若另建工作树，记录实际路径和基线提交，不覆盖历史工程与结果。
- `layer3.1.conv1`，输入输出 HWC 为 14×14×256，3×3、stride 1、padding 1。物理输出 Tile 仍为 4×4×8。`m=4*row+col` 是 Tile 内物理位置，`oc_base=0/248` 分别对应通道 0～7、248～255。
- Vivado/XSim 2023.2 行为仿真沿用 G9 工程器件 `xc7a100tcsg324-1` 和 10 ns 时钟。`FULL_LAYER=0`，`cfg_mode=2`，`SQUARE=ACT_REUSE=MASK_TAIL_CENTERS=1`。保持 8×8 PE、P=2、INT8、INT32 累加、4 个 64 通道批、K=576、288 pair/段、Q24 五级后处理。
- 沿用 `reference/p7f_layer3_1` 的 `manifest.json` 和 input、weights、biases、multipliers、prefix、acc、output、tail 向量。只用 conv1，未越界位置查 `output.mem`，越界位置查对应通道的 `tail.mem`。启动前每次原样写 16 个零 shortcut 字。所有变体用相同写接口、空确认间隔、读回节拍、复位策略。
- 每个测试点都在同一次运行下按 B→C→D→E 顺序执行，每个变体一次。旧 G2 与 G9 用于交叉核验。G10 的 B 要与 C/D/E 同轮新跑。

### 1.2 四个变体

沿用 G9 的实例名和 CSV 标签。三个静态参数依次为 `SKIP_EMPTY_GROUP / SKIP_EMPTY_COMPUTE / SKIP_EMPTY_OUTPUT`。

| 组别 | 实例 / variant | 开关 | 空组实际行为 |
|---|---|---|---|
| B | `baseline / reuse_2x2` | 000 | 写入激活和权重，逐中心屏蔽，完成所有 K 与后处理 |
| C | `skip_load / reuse_2x2_skip` | 100 | 取消载荷，保留每段空确认与 K，实际送入 PE 的两路数据受保护置零 |
| D | `joint / reuse_2x2_joint` | 110 | 空组没有 LOAD 和 K，直接把零 INT32 送入后处理，仍写回和读取 |
| E | `full_skip / reuse_2x2_full_skip` | 111 | 空组不进入任何工作状态，没有相应输出写、主机读、内部 BRAM 读或响应 |

### 1.3 六个测试点和预期路由

表中 `live[3:0]` 的 bit g 表示第 g 组至少有一个有效中心。坐标按 `(origin_y,origin_x)` 排列。每行各运行 `oc_base=0` 和 `248`。

| 类型 | 原点 | 中心 mask | live | 空组 | D/E 执行 K 的逻辑段号 n | E 输出物理 m 集合 |
|---|---|---|---|---|---|---|
| 完整区域 | (4,4) | `FFFF` | 1111 | 无 | 0～63 | 0～15 |
| 右边界 | (4,12) | `3333` | 0101 | g1、g3 | **0～15，32～47** | 0,1,4,5,8,9,12,13 |
| 下边界 | (12,4) | `00FF` | 0011 | g2、g3 | 0～31 | 0～7 |

g0～g3 的成员依次为 `[0,1,4,5]、[2,3,6,7]、[8,9,12,13]、[10,11,14,15]`，掩码分别为 `0033/00CC/3300/CC00`。每组按 ct 再按 slot 执行，`n=16*g+4*ct+slot`。B/C 每例都是 64 个实际段。D/E 只保留有效组的逻辑段号。物理写按组和槽顺序，主机读按物理 m 升序、每位置 lane 0～7。下边界 E 的写顺序为 `0,1,4,5,2,3,6,7`，读位置顺序为 `0,1,2,3,4,5,6,7`。

## 2. 开始前先检查基线

在 PowerShell 执行以下命令，Python 只读验证向量、复算模型并检查 G2 与 G9 归档，不会生成 RTL 或发起仿真。

```powershell
Set-Location -LiteralPath 'D:/resnetcnn/experiments/p8g_tile/P8G7'
git status --short
git rev-parse --short HEAD
python -B ../check_p8g10_tile.py --repo . --history
```

无归档的独立工作树可用 `--repo` 指向上面的原始 P8G7 做历史检查，在新树另跑不带 `--history` 的向量预检。将两边 G9 DUT 源码和 P7-F 输入哈希对齐。脚本只依赖 Python 3 标准库、仓库内 `verification/check_p8g2_tile.py` 与参考向量。保留原有 `check_p8g_followup.py` 用于旧实验。新脚本支持多个坐标和不同通道组，消除了右下角固定 mask、固定 32 个有效输出的假设。

## 3. 在 G9 基础上改哪些文件

**优先原封不动地复用 G9 DUT。** [原 RTL](P8G7/rtl/fpga_system_top_p8g9_layer31_shape_tile.sv) 已实现 `empty_at`、`active_groups`、`pick_group`、`after_g`、旁路恢复和 `written_q`。本轮要验证它能否处理其他掩码。若真实 RTL 缺陷暴露，先记录失败波形，再单独提交最小修复并复跑受影响基线。禁止把三个坐标硬编码到 DUT。

| 来源 | G10 新文件 | 改法 |
|---|---|---|
| [G9 case 驱动](P8G7/tb/p8g9_layer31_tile_case.sv) | `tb/p8g10_layer31_tile_case.sv` | 模块改名，保留 `fpga_system_top_p8g9_layer31_shape_tile` 实例。放开右下角限制，修正 C 覆盖条件、E 保护地址及多次运行复位 |
| [G9 仿真顶层](P8G7/tb/tb_p8g9_layer31_tile_perf.sv) | `tb/tb_p8g10_layer31_tile_perf.sv` | 一次启动六个测试点，每个测试点顺序执行四路，添加动态参考值和覆盖汇总 |
| [G9 工程入口](P8G7/verification/setup_p8g9_layer31_tile.tcl) | `verification/setup_p8g10_layer31_tile.tcl` | 改 namespace、项目、simset、TB、日志和归档路径。`design_top` 及 RTL 清单中的模块名仍为 G9 |
| [新预检脚本](check_p8g10_tile.py) | 已随方案提供 | 直接使用，不需再写一份，不要修改旧版 G9 校验器 |

### 3.1 顶层从单点改成六点循环

1. 原顶层第 9 行的 `LAST_ORIGIN` 与固定 `oc_base=0` 改为循环中设置。先加载一次向量，打开一次输出文件、写一次表头。每轮重新打包 `tail_lanes`，必须用 `tail_reference[oc_base+lane]`。bias、multiplier、weight、acc、prefix 和有效输出地址也检查通道基址。不要在外层循环前固定前 8 个 tail。
2. 保留四实例。增加传入的 `guard_csv` 句柄，保持四路顺序运行，避免多个 case 同时写一张表。以下是替换原顶层第 70～95 行的结构示意。写入新坐标后给组合逻辑时间稳定，等待 case 的 `completed`，不要只等待 DUT 的 done。

```systemverilog
for (int id=0; id<6; id++) begin
    case (id/2)
        0: begin origin_y=4;  origin_x=4;  physical_mask=16'hffff; end
        1: begin origin_y=4;  origin_x=12; physical_mask=16'h3333; end
        2: begin origin_y=12; origin_x=4;  physical_mask=16'h00ff; end
    endcase
    oc_base = (id%2)*(CHANNELS-LANES);
    for (int lane=0; lane<LANES; lane++) begin
        if ($isunknown(tail_reference[oc_base+lane])) $fatal(1,"bad tail");
        tail_lanes[lane*32 +: 32] = tail_reference[oc_base+lane];
    end
    for (int v=0; v<4; v++) begin
        @(posedge clk); launch[v] = 1'b1;
        @(posedge clk); launch[v] = 1'b0;
        @(posedge completed[v]);
    end
    // Compare physical (m,lane), update counts, then advance to the next case.
end
```

3. 每点先清本点 `seen`，B/C/D 的所有 128 个物理读回都要相等并对照 P7-F。E 仅对保留的物理位置比较，不能比较未输出的数组元素。将 `valid_values != 32` 改成 `valid_values != $countones(physical_mask)*LANES`。另设跨六点的 HWC 索引集合，使用 `output_idx`，六点合计每变体 **512 个不同的有效输出**，不要把四个变体重复计入同一个唯一性集合。
4. 一次性打开五份 CSV，等全部 24 次运行和 4 次保护测试通过后再关闭。每个完成标记打印坐标、oc、开关、mask、周期和计数。仅最后输出一次 `PASS: P8-G10 layer3.1.conv1 six cases B/C/D/E`。单例保留原 watchdog，总 watchdog 建议留 2,000,000 拍。四路 24 次预测 `start_to_done` 总计 854,616 拍，仅供配置超时，不是整层性能。

### 3.2 case 驱动必须修改的四处

**① 放开固定掩码。** 原 `DR_IDLE` 第 737～742 行在 `build_schedule()` 后硬性要求 `0033`。保留由坐标计算的 `requested_mask`，并用独立测试点表断言 mask、live 和通道组是否合法。不要用 DUT 的请求决定期望。下面的 `want_mask/want_live` 可在驱动块顶部声明。

```systemverilog
if      (origin_y==4  && origin_x==4)  begin want_mask=16'hffff; want_live=4'b1111; end
else if (origin_y==4  && origin_x==12) begin want_mask=16'h3333; want_live=4'b0101; end
else if (origin_y==12 && origin_x==4)  begin want_mask=16'h00ff; want_live=4'b0011; end
else $fatal(1,"unexpected G10 origin");
if (oc_base!=0 && oc_base!=248) $fatal(1,"bad oc_base");
if (expected_mask !== want_mask || live !== want_live ||
    emit_mask !== (SKIP_EMPTY_OUTPUT ? want_mask : 16'hffff))
    $fatal(1,"bad G10 schedule");
```

这三个测试点的有效区域恰好由完整的 2×2 组组成，所以 E 的 `emit_mask==want_mask`。任意部分有效组仍应保留其四个位置，不能将该等式写成通用 RTL 规则。保留原 `DR_FIRST_LOAD` 将外部 mask 扰动为 FFFF 的检查，边界用例在整个 busy 期间的 `dut.mask_q` 必须保持本例掩码。

**② 修正 C 的覆盖断言。** 原 `check_tile` 第 631 行要求 C 的 `stale_hits` 与 `zeroed_feed_pairs` 均非零。完整区域不存在空组，这条断言会误报。改为按空组数判断。`zeroed_feed_pairs` 必须来自受保护的有效 FEED 实测，禁止用预测填表。

```systemverilog
expected_zero = (SKIP_EMPTY_GROUP && !SKIP_EMPTY_COMPUTE)
                ? (GROUPS-$countones(live))*CHUNKS*SLOTS*PAIRS_PER_SEGMENT : 0;
if (zeroed_feed_pairs != expected_zero) $fatal(1,"zeroed FEED count");
if (expected_zero == 0 && stale_hits != 0) $fatal(1,"unexpected stale hit");
if (expected_zero != 0 && stale_hits == 0) $fatal(1,"missing stale-data coverage");
```

保留 C 对非空组原始激活、权重及 PE 输入的逐拍核对。若实际没有命中非零旧值，先记录为覆盖不足，另做同坐标的计时外扰动验证，不得降低正常功能验收标准。完整区域 `logical_masked_nonzero8` 应为 0。右边界和下边界的逻辑参考分别为 1,495 和 1,456，来自 G2 的原始数据和 P7-F 独立枚举，仅作参考，不计作 D/E 的实际读数。

**③ 保留原有多表调度，核对恢复路径。** G9 的 `build_schedule` 已生成 `exec_id`、`posts_before`、`sums_after`、`post_order` 和 `read_order`。保留原始逻辑段号 `n=exec_id[sums]` 以及下降沿驱动的 `exec_id[drive_segment]`，不能用连续完成数代替 n。原 `post_order` 存的是 `g*4+s`，先解组号和槽号，再用 `expected_m(g,s)` 求物理地址。第 497 行的 segments 文件也要写 n。读取按 `read_order`，继续检查 `posted`、`written_q`、`lane_seen`、`read_mask` 及响应延迟。

- **右边界 C** 在 g1 送零之后，g2 的第一段 n=32、m=8、ct=0 必须发起新载荷，`omit_segment_q` 应在 START_K 解除，FEED 恢复真实输入。
- **右边界 D** 在 g1 的 m=7 最后一笔 post 写回后，必须切回 g2 的 LOAD，`bypass_q=0`，`chunk_idx=0`、`slot_idx=0`。此时 `posts_before[2]=8` 且已完成 16 段。g2 第一个 K 段须正常清累加、以 ct=0 覆写旧部分和，8 lane prefix 全部匹配。
- **右边界 E** 在 g0 的 m=5 最后一笔写回时，`run_set=0101`、`next_pick=3'b110`。下一工作状态直接为 g2 LOAD，`posts_before[2]=4`，已完成 16 段。禁止访问 g1、g3。g2 的 m=13 写完才可 FINISH。D/E 的 `sums_after=[16,16,32,32]`。
- **下边界 E** 的 `run_set=0011`，g0 后 `next_pick=3'b101`，正常进入 g1 的 n=16、m=2。最后 m=7 写完进入 FINISH，g2/g3 所有工作计数为 0。D/E 的 `sums_after=[16,32,32,32]`。
- **完整区域** 的 C 没有送零段、D 没有零值旁路、E 不应跳过任何组。每个变体各运行 64 段。每轮运行前清空计数、已读/已写位、组活动和保护状态，防止上一个原点或通道组的数据被当成本轮有效证据。四个 DUT 独立复位，保持 `driver_state`、`completed` 和 `tile_active` 的原来握手。

**④ 读保护改成动态地址。** 第 682～722 行旧任务固定注入 m=2、再读 m=5，并且每次以 w 模式打开同名文件。下边界 m=2 是合法地址，完整区域没有非法空间地址。改为顶层统一打开 `p8g10_guard.csv` 并将句柄传入 case。第 842 行只在 `SKIP_EMPTY_OUTPUT && emit_mask!=16'hffff` 时调用。共 4 次，无完整区域负例。

| 原点 | oc_base | 拒绝地址 (m,lane) | 随后合法读 (m,lane) | P7-F 参考值 |
|---|---:|---|---|---:|
| (4,12) | 0 | (2,0) | (13,1) | 7 |
| (4,12) | 248 | (2,0) | (13,6) | 18 |
| (12,4) | 0 | (8,0) | (7,1) | 7 |
| (12,4) | 248 | (8,0) | (7,1) | 13 |

1. 保留 `check_tile() → tile_active=0 → 保护测试 → 复位 → completed`。先断言 `dut.written_q===emit_mask`，非法位未写，合法位已写，读响应已排空。`emit_mask` 与上一轮正式读回数组在保护测试结束前必须保持。
2. 只在计时外为非法 m 写入测试图样 `{8{32'h12345678}}` 和 `mask_mem[bad_m]=8'hff`。改掉原任务内所有硬编码的 mem 下标、地址、lane、参考索引与日志文案。故意读 bad 时采 `rd_accept` 和内部 `rd_en`，响应拍再采两个 valid，四者必须均为 0。
3. 下一拍按表读 good，两个启用和两个响应 valid 均为 1，实际值须同时匹配 `readback[good_m*LANES+good_lane]` 与独立 P7-F 参考，撤销读命令后两个 valid 恢复 0。把各时间点的真实采样值存入局部变量再落盘。保护读不计入四张正式 CSV、周期或组活动。
4. 增加计时外的译码函数检查。可在顶层层次调用 `full_skip.dut.active_groups` 和 `full_skip.dut.pick_group`，至少覆盖 `FFFF→1111`、`3333→0101`、`00FF→0011`、`0033→0001`、`0020→0001`（只有非首槽有效）、`0400→1000` 和 `0000→0000`。对候选集合 `0100` 要选 g2，对空集合返回 bit2=0。记录结果，不向正式性能表添加测试点。

## 4. 周期模型、覆盖量与放行条件

**以下为预测，待 XSim 实测。** 同一类原点的两个通道组周期应相同，输出数值应各自查参考。右边界和下边界不能合并为一个测试点，虽然两种单边的理论周期相同。

| 每次 Tile 事件 | 完整区 B/C/D/E 各自 | 单边 B | 单边 C | 单边 D | 单边 E |
|---|---:|---:|---:|---:|---:|
| 实际装载次数 / 省去次数 | 16 / 0 | 16 / 0 | 8 / 8 | 8 / 8 | 8 / 8 |
| LOAD 确认 / 空确认 | 64 / 48 | 64 / 48 | 64 / 56 | 32 / 24 | 32 / 24 |
| 激活字节 / 其中 pad 字节 | 16,384 / 0 | 16,384 / 8,192 | 8,192 / 2,048 | 8,192 / 2,048 | 8,192 / 2,048 |
| 权重写入，64 bit 字 | 9,216 | 9,216 | 4,608 | 4,608 | 4,608 |
| K 段 / 跳过 K 段 | 64 / 0 | 64 / 0 | 64 / 0 | 32 / 32 | 32 / 32 |
| 请求和 FEED 各自 | 18,432 | 18,432 | 18,432 | 9,216 | 9,216 |
| `pad_feed8` | 0 | 21,504 | 21,504 | 3,072 | 3,072 |
| `zeroed_feed_pairs` | 0 | 0 | 9,216 | 0 | 0 |
| prefix / final INT32 项 | 384 / 128 | 384 / 128 | 384 / 128 | 192 / 64 | 192 / 64 |
| 旁路组 / 旁路零值 lane | 0 / 0 | 0 / 0 | 0 / 0 | 2 / 64 | 0 / 0 |
| 全流程跳过组 | 0 | 0 | 0 | 0 | 2 |
| post 启动 / 物理字写回 | 16 / 16 | 16 / 16 | 16 / 16 | 16 / 16 | 8 / 8 |
| 有效 / 尾部读回 | 128 / 0 | 64 / 64 | 64 / 64 | 64 / 64 | 64 / 0 |
| `load_cycles` | 25,729 | 25,729 | 12,929 | 12,865 | 12,865 |
| `start_k_cycles / wait_k_cycles` | 64 / 19,392 | 64 / 19,392 | 64 / 19,392 | 32 / 9,696 | 32 / 9,696 |
| `send_post_cycles / wait_post_cycles` | 16 / 80 | 16 / 80 | 16 / 80 | 16 / 80 | 8 / 40 |
| **`start_to_done`** | **45,281** | **45,281** | **32,481** | **22,689** | **22,641** |
| **`start_to_last_read`** | **45,409** | **45,409** | **32,609** | **22,817** | **22,705** |

设 X 为激活写入次数、W 为权重字写次数、N 为真实段数、P 为真实 post 位置数、R 为正式读请求数。沿用 G9 的计时边沿与 host 节拍。

```text
LOAD = X + W + 2*N + 1
K    = N + 303*N
POST = P + 5*P
start_to_done      = LOAD + K + POST
start_to_last_read = start_to_done + R
```

`start_to_last_read` 计到最后一次读地址采样，首地址在 done 后 1 拍。写回发生在 WAIT_POST 末拍，不能再次加上写回拍数。保护读、复位、预装与日志均不计入。每个普通计算组有 16 个 K 段、4,608 次 FEED、4,832 拍 array_enable。单边保留 60×256 个按位置计数的图内激活值，因此 B/C 的 FEED 补零量为 `18,432×2−15,360=21,504`，D/E 为 `9,216×2−15,360=3,072`。

| 单边比较 | 少写载荷 | 省空确认拍 | 省 K 调度拍 | 省 post 拍 | 总省拍 | 计到末次读地址省拍 |
|---|---:|---:|---:|---:|---:|---:|
| B→C | 12,800 | 0 | 0 | 0 | 12,800 | 12,800 |
| C→D | 0 | 64 | 9,728 | 0 | 9,792 | 9,792 |
| D→E | 0 | 0 | 0 | 48 | 48 | 112 |
| B→E | 12,800 | 64 | 9,728 | 48 | 22,640 | 22,704 |

单边 B→E 预测周期降幅约 50.00%，加速比约 2.00×。完整区四路预期差值均为 0。先按每个物理位置与 lane 对齐结果，再按同一点的变体配对算差值。对相同周期但组路由不同的两个边界，必须分别检查原始组号、掩码、写地址、读地址、输出值及恢复路径。若实测与模型不符，保留原始记录，报告首个异常和五阶段残差，不得调整参考值掩盖差异。

## 5. 运行入口与归档

### 5.1 新建 Vivado/XSim 入口

在 `setup_p8g10_layer31_tile.tcl` 中用 `::p8g10_layer31_tile`、`p8g10_layer31_tile` 项目和 `sim_p8g10_layer31_tile`。更新 TB 源、top、归档列表、wave 路径和打印文本。保留 G9 DUT、`tb_fpga_system_top_p8f_layer3_1_tile_perf.sv` 的 fixture/perf 包和原有 RTL 依赖。保留 `P7F_LAYER31_DATA_DIR`、`xsim.simulate.runtime=0ns`，setup 最后一行返回新 simset。不要整体替换 G9 名称导致找不到 DUT。

在独立 Vivado 2023.2 Tcl Console 执行以下命令。复制 G9 的 trace 过程，保持原来的四实例名和 `dut` 层次名，将层次根改为 `/tb_p8g10_layer31_tile_perf`。

```tcl
cd D:/resnetcnn/experiments/p8g_tile/P8G7
set sim [source verification/setup_p8g10_layer31_tile.tcl]
launch_simulation -simset $sim -mode behavioral
::p8g10_layer31_tile::trace
run all
close_vcd
```

VCD 至少保留 start、done、busy、state、mask_q、组号、slot、ct、m、run_set、next_pick、omit、bypass、LOAD 子请求、两类写、K 启动、clear、pair、FEED、sum、post、written_q、输出读写及 valid。保留 C 的 raw/有效 pair 和 E 的 guarding。追加原点及 oc_base 或在日志中输出每个 case 的时间戳。不要为抓波形改动 DUT 时序。右边界以 g0 最后一笔写为对齐点，核对 C/D/E 恢复至 g2 的事件，另截下边界 m=7 后的 FINISH 和两次地址保护响应。

### 5.2 文件格式

将当前轮归档到 `reports/p8g10_layer31_tile/<run_id>/`，每次使用新目录。前四张表沿用 G9 的原表头、列名大小写和整数十进制格式。变体名用第 1.2 节的字符串。每行都要能按 `origin_y,origin_x,oc_base,variant` 区分，不要用同名文件覆盖前一个 case。以下行数不含表头。

| 文件 | 合计行数 | 验收方式 |
|---|---:|---|
| `p8g10_tile_perf.csv` | 24 | 六个测试点各四路，时间戳、参数开关、掩码、覆盖计数 |
| `p8g10_segments.csv` | 1,280 | 完整区每点 256 段，两种单边每点 192 段。按真实 sum 事件记录，保留原始 n |
| `p8g10_groups.csv` | 96 | 每路 g0～g3 各一行。E 被跳过的组也有活动汇总行，实际工作事件全为 0 |
| `p8g10_readback.csv` | 2,816 | 完整区每点 512 行，单边每点 448 行。只记真实响应，带原始 m、lane 和读地址采样周期 |
| `p8g10_guard.csv` | 4 | 仅 E 两种单边 × 两个 oc_base，每条非法读及其后合法读合为一行 |

下列五行依次为各文件表头，可直接用于 `$fdisplay`。

```csv
variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read
variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs
variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses
variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle
variant,origin_y,origin_x,oc_base,written_mask,bad_m,bad_lane,bad_accept,bad_bram_rd,bad_valid,bad_lane_valid,good_m,good_lane,good_accept,good_bram_rd,good_valid,good_lane_valid,good_value,drain_valid,drain_lane_valid
```

- `posted_mask`、`read_mask` 与 `written_mask` 均为十进制。FFFF=65535，3333=13107，00FF=255。B/C/D 物理输出掩码始终为 65535。E 按三种空间原点取上述对应值。
- `group_empty` 表示几何事实。`bypass_compute` 仅 D 的空组为 1。`skip_entire` 仅 E 的空组为 1。`skip_payload` 仅 C 在实际执行的空组首槽置 1。`skipped_loads=sum(skip_payload)+4×(bypass_groups+skipped_groups)`。
- 首个 LOAD 的额外一拍归 g0。本轮 g0 均有效，普通组 LOAD 为 6,432 拍加 g0 的 1 拍。C 空组各占 32 拍，D/E 空组为 0。`req_cycle` 从本 Tile 的 start 计起，末行应等于 `start_to_last_read`。
- `p8g10_guard.csv` 的 bad/good 指第 3.2 节两个真实请求的地址、lane、接受信号、BRAM 读使能与返回 valid。`written_mask` 来自 DUT，`good_value` 取实际返回数据，drain 为撤销请求后有效信号。输出结果既要通过脚本又要有对应波形。

### 5.3 Python 结果复核

将完整 Vivado 会话中属于本轮的输出保存为 `vivado_xsim.log`，保留 PASS、`$finish` 和关闭 VCD 的记录。G9 的 `simulate.log` 曾为空，需核对实际运行日志。以下路径按真实 run_id 替换。

```powershell
Set-Location -LiteralPath 'D:/resnetcnn/experiments/p8g_tile/P8G7'
$run = 'reports/p8g10_layer31_tile/<run_id>'
python -B ../check_p8g10_tile.py --repo . --results $run --log "$run/vivado_xsim.log"
```

`--g10` 是 `--results` 的同义参数。`--log` 检查单一总 PASS 行和明显仿真错误。只运行脚本默认预检时，不会判定 G10 已完成。`--history` 只复核既有 G2/G9 结果。`--results` 要求五张表和全部 24 个运行键，逐项核对周期、原始段号、位置、读序、每组事件与保护数据。脚本不解析 VCD，仍须核对 TB 断言与波形。归档本轮用到的方案、检查脚本及其输出，记录 Git 版本、工具版本和实际复现命令。

## 6. 最终交付与下一阶段

交回 `reports/P8G10_完整区域与边界四组对照实验报告.md`、新增 TB 与 Tcl、五张实测 CSV、完整会话日志、检查记录、VCD 及关键窗口截图。报告首段分别列出完整区无周期回退、右边界跨空组恢复、下边界终止、数值一致性和旧数据保护的状态。附 24 行结果、三个原点各自的四组比较及每个异常的第一处证据。报告说明读回协议差异与耗时边界。

右下角可在讨论中引用已归档 G9 的 `(12,12,0)` 数据，单独注明来源。本轮未测右下角 oc_base=248，也未连续运行所有 Tile。**不能对六个抽样点简单平均后作为整层收益。** G10 验证几何路径。G11 才按实际位置权重与 Tile 间开销测量整层，尤其要验证不复位连续执行。G12 再在同一器件、相同约束下测量跳组控制、旁路及写保护的资源和时序。
