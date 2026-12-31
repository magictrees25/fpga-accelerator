# P8-G13a｜layer3.1.conv2 的 2×2 联合复用与无效空间组全流程跳过（B/E 两组）

**单 Tile 实验交接稿** · 基于 `P8G12` 提交 `2738987b4f412567633f92fed415098d23e035e8`  
**附件** · [check_p8g13a_conv2_tile.py](check_p8g13a_conv2_tile.py) · Python 3.6+，仅用标准库  
**当前状态** · G12 历史数据与 Python 整数预检通过。本文列出的 G13a 周期和读回数是验收预期，尚未运行新的 RTL 仿真。

**本版执行范围**　只实例化 B（000）和 E（111），每组 8 个独立测试点，共 16 次正式运行。另做 6 次 E 组读保护。G10～G12 已在 conv1 上完成分阶段对照，G13a 只回答真实残差加入后有效结果是否一致、全流程跳过一共节省多少拍。无需补跑 C、D，也不把它们在 conv1 上的独立收益写成 conv2 实测。

## 1. 本轮做什么

本轮验证在第二层卷积带有真实恒等捷径的情况下，G9 的 2×2 联合复用、空组跳过、后处理和输出保护能否一起正确工作。

**建议保持计算 RTL 不变，新增 conv2 专用仿真适配。** 复用 G10 的单 Tile 驱动和 G12 已验证的 G9 计算核。把 G11 的 conv1 实际输出按 HWC 重组作为主支输入，把 P7-F 的块输入接到恒等捷径。每次仿真任务只运行一个物理 Tile，四类空间位置各取首末通道组，每个点独立复位后先跑 B，再独立复位跑 E。

```text
P7-F 块输入 X ──────────────────────→ 符号扩展后写入 skip_mem[m] ──────────┐
                                                                        ↓
G11 E 的 conv1 实际读回 M → 2×2 窗口 → conv2 计算 → 加偏置 → Q24 重定标 → 加 X
                                                                        ↓
                                                               ReLU / 饱和 → Y
```

本轮只验证 conv2。M 是归档回放，不能据此声称本次已完成 conv1 → conv2 实时串联。先不动整网、板级接口、E203、layer3.0 和 layer4，不把上次 `check_p8g13_network.py` 的 G_BC/G_EC 配置当作本轮目标。该旧脚本固定 conv2 为 F-C。

## 2. 对照组与试验点

### 2.1 两个正式版本和一条历史参照

**共同参数**　14×14×256 输入输出，3×3、stride 1、padding 1，4×4 个物理输出位置 × 8 个输出通道。输入通道分 4 批，每批 64，K=576。`cfg_mode=2'd2`，`ACT_REUSE=1、MASK_TAIL_CENTERS=1、SQUARE=1`。G9 的三个参数为静态开关，顺序是 `SKIP_EMPTY_GROUP / SKIP_EMPTY_COMPUTE / SKIP_EMPTY_OUTPUT`。

| 组 | 三开关 | 无效空间组怎么处理 | 要回答的问题 |
|---|---|---|---|
| B | 000 | 保留全部流程，无效中心送零 | 2×2 带真实捷径的功能与周期基线 |
| E | 111 | 空组跳过装载、计算、后处理、写回与正式读回 | 有效输出是否与 B 一致，全流程跳过共节省多少拍 |

**仅作历史参照的 F-C。** 从 [P8-F 完整残差块逐 Tile 数据](P8G12/reports/p8f_layer31_conv2_block/p8f_layer31_conv2_block.csv)筛选 `group=C/C, layer=conv2`，按 `origin_y、origin_x、oc_base` 配对。历史 F-C 的 `start_to_done` 为 47,329 拍，每块激活 18,432 B、权重 9,216 个 64 位字。G-B 预计为 45,281 拍、16,384 B、9,216 个 64 位字，减少 2,048 B 和 2,048 拍。两版的首读节拍不同，只比较上述共同指标。若需要严格同一驱动的形状对照，再单独补跑 1×4。本轮直接复用 F-C 旧记录，无须重跑。历史文件中的 `C/C` 是 P8-F 的配置名，不计入 G13a 正式运行和结果 CSV。

### 2.2 测试矩阵

`oc_base=0、248` 分别代表输出通道 0～7、248～255。下表的非零捷径和输出改变数按这两个通道组的顺序列出，已经用选定的 P7-F 向量独立复算，并与 F-C 历史行核对。

| 原点 (y,x) | F-C Tile ID | 有效掩码 | 有效组 | 每次有效值 | 非零捷径 | 加入残差后改变的输出 |
|---|---|---|---|---:|---|---|
| (4,4) | 160 / 191 | FFFF | g0 g1 g2 g3 | 128 | 53 / 44 | 25 / 22 |
| (4,12) | 224 / 255 | 3333 | g0 g2 | 64 | 45 / 25 | 35 / 19 |
| (12,4) | 416 / 447 | 00FF | g0 g1 | 64 | 42 / 33 | 30 / 24 |
| (12,12) | 480 / 511 | 0033 | g0 | 32 | 20 / 17 | 15 / 12 |

每版共 576 个不同有效 HWC 地址，279 项捷径非零，182 项最终输出和关闭捷径的参考不同。故意把 M 当成 X 时，Python 预计有 219 项与正确结果不同。这些数字可用于检查漏接、错接，不要求运行一版错误 RTL。当前 X 全部非负，只能验证这批实际数据，不能外推负值符号扩展覆盖率。

**首个调试点**建议先选 `(12,12,0)`。B 应计算 64 段并读回 128 项，E 只执行 g0 的 16 段，读回 32 项。32 项中 15 项会被残差改变。随后用 `(4,12,0)` 验证 g0 跳过 g1 后恢复 g2。调试完成再一次性跑全矩阵，不能用两点短测顶替正式报告。

## 3. 准备工作树与数据

### 3.1 Windows 预检

```powershell
$base = 'D:\resnetcnn\experiments\p8g_tile'
$old = Join-Path $base 'P8G12'
$new = Join-Path $base 'P8G13a'
$check = Join-Path $base 'check_p8g13a_conv2_tile.py'
git -C $old worktree list
git -C $old branch --list P8G13a
python -B $check $old
```

成功的最后一行以 `PASS preflight only` 开头。若工作树不存在、分支也不存在，才执行下面的创建步骤。已有分支时使用已有版本，保留未提交文件，不要覆盖旧工程。所有 G13a 改动在新工作树内完成。

如果已有旧的 G13a 方案或脚本副本，以本次同名附件为准。执行预检时应看到 `B/E model: tile_perf=16 groups=64 segments=800 post_inputs=1600 readback=1600 guard=6`。已有工作树时也要核对 `verification` 下的脚本版本，用新的输入和结果目录，避免混用旧版数据。

```powershell
git -C $old worktree add -b P8G13a $new 2738987b4f412567633f92fed415098d23e035e8
Copy-Item -LiteralPath $check -Destination (Join-Path $new 'verification\check_p8g13a_conv2_tile.py')
Set-Location -LiteralPath $new
python -B verification/check_p8g13a_conv2_tile.py . --prepare verification_results/p8g13a_inputs
```

`--prepare` 只创建新目录，已有同名目录时请指定另一个新路径，并同步 Tcl 的输入路径。默认运行不写文件，不调用 Vivado。四个准备文件如下。

| 文件 | 用途 |
|---|---|
| `conv1_from_g11_e.mem` | 主支激活 M，50,176 个 8 位值，HWC 顺序。唯一送入 DUT 的新生成文件。 |
| `predicted_tiles.csv` | 16 行预测（B、E 各 8 行），按 G10 计时方式列出性能、掩码、写入量等，绝不能复制为实测。 |
| `lane_oracle.csv` | 8×16×8 个物理输出的部分和、最终累加、偏置、乘数、残差及结果。仅供排错。 |
| `guard_plan.csv` | 6 行计时外读保护点，供 TB 确定非法和合法地址，合法读出的数值只能用来比对。 |

脚本核对 13 个设计文件和 4 个原始模板、G12 的 B/E 开关、P7-F manifest 及 8 份向量。预检仅接受指定 G12 设计版本和 P7-F 样本，禁止用 P7-M 混跑。若文件指纹不符，先核查版本和差异。若发现必须改计算 RTL，另分实验版本并记录新旧对照，不能直接沿用 G12 的 OOC 结论。

### 3.2 输入、权重和整数参考

- M 来自 [G11 实际读回 CSV](P8G12/reports/p8g11/p8g11-layer31-full.BRKl5w/p8g11_readback.csv) 的 `reuse_2x2_full_skip`。按物理 m 和 lane 重组，不可按 CSV 行序直接装入。检查 50,176 个地址无缺失、重复、尾部和未知值，逐项匹配 P7-F conv1 输出。
- X、权重、量化参数和参考均来自 [P7-F 向量目录](P8G12/reference/p7f_layer3_1/manifest.json)。X 使用 `input.mem`，与 M 分开保存。参考 `output.mem` 只用于核对。保留 `G11 实测回放` 标记，任何路径缺失都应报错。
- 令 `P=50,176`，`W=589,824`，`oc=oc_base+lane`，`m=4×row+col`。先判断位置有效，再计算 `i=((origin_y+m/4)×14+origin_x+m%4)×256+oc`，使用整数除法。无效位置绝不索引下一行或越过数组。

| 项目 | conv2 索引 |
|---|---|
| 主分支输入 | 从 M 取窗口，图外位置补 0；无效输出中心在送入 PE 时屏蔽 |
| identity shortcut | 有效位置取 `X[i]`，有符号扩展到 INT32；无效位置为 0 |
| `weights.mem` | `W + ((k/64)×256 + ct×64 + k%64)×256 + oc`，`ct=0..3、k=0..575` |
| `biases.mem / multipliers.mem` | `256+oc` |
| `prefix.mem` | `(3+ct)×P+i`，ct=0、1、2 对应前 64、128、192 个通道 |
| `acc.mem` | `P+i`，全部 256 通道累加 |
| `output.mem` | `P+i`，以 32 位容器保存的最终结果 |
| `tail.mem` | `256+oc`，仅 B 检查越界输出值 |

按 [五级后处理 RTL](P8G12/rtl/requant_branch_p8b.sv)保持重定标、残差加法和 ReLU 的顺序。实现参考时使用宽整数，不用浮点 round。

```text
product = (acc + bias) × multiplier
rounded = sign(product) × ((abs(product) + 2^23) >> 24)
branch_only = min(127, max(0, rounded))
Y = min(127, max(0, rounded + signed_skip))
```

尾部中心的累加和与 skip 都为 0，但偏置和重定标仍有作用。例如该样本 conv2 的 `tail[256] = 3`。B 组应按 `tail.mem` 逐项校验尾部结果。E 组必须完全跳过对应输出。

## 4. G12 基础上的文件改动

**沿用 G12 的 [G9 计算核](P8G12/rtl/fpga_system_top_p8g9_layer31_shape_tile.sv)**。它已有 `skip_mem[0:15]`、`in_skip` 和 `in_residual_en`。`cfg_mode=2` 时已启用残差加法。G10 验证 conv1 时预装全零，本次改为真实 X。不要在 TB 或累加部分和中另加一次残差。

| 新增文件 | 起点与改动 |
|---|---|
| `tb/p8g13a_conv2_fixture.sv` | 参考 [原 P8-F 包](P8G12/tb/tb_fpga_system_top_p8f_layer3_1_tile_perf.sv)前两个 package 及 [F 的双卷积驱动](P8G12/tb/tb_p8f_layer31_8tiles.sv)。定义独立 `package p8g13a_conv2_fixture`，实现 conv2 数据访问。 |
| `tb/p8g13a_layer31_conv2_tile_case.sv` | 从 [G10 case](P8G12/tb/p8g10_layer31_tile_case.sv)复制改名，改 import，真实预装捷径、四类位置、读保护、后处理跟踪与 CSV。 |
| `tb/tb_p8g13a_layer31_conv2_tile.sv` | 从 [G10 顶层](P8G12/tb/tb_p8g10_layer31_tile_perf.sv)复制改名，按 8 点 × 2 组顺序调度并比对。 |
| `verification/setup_p8g13a_layer31_conv2_tile.tcl` | 从 [G10 Tcl](P8G12/verification/setup_p8g10_layer31_tile.tcl)复制，使用独立的仿真工程、fileset、结果路径及 VCD。 |
| `verification/check_p8g13a_conv2_tile.py` | 直接复制随附脚本。可选另写波形复核脚本，避免改动既有验收条件。 |

### 4.1 专用 fixture 与 case 驱动

1. 在新 fixture 中复制所需常量、`tile_t`、`perf_t` 和函数。可将原两个 package 的定义合到新包里，替换 case 的两个旧 import，避免同名函数被旧定义覆盖。分别声明 `input_q`（M）与 `shortcut_q`（X）。`load_vectors` 从原目录读 X、双层权重和参考，另用 `+P8G13A_M_MEM` 指向预检生成的 M。装入后比对所有 `input_q[i]` 与 `golden[i]`，不得把 golden 直接赋给 M。
2. 用第 3.2 节偏移修改 `weight_word、expected_sum、expected_output`。同时改 case 的 `window_byte`、原始 RAM 值检查、`raw_activation`、`activation` 和顶层的 `tail_lanes`。激活全部取 M，偏置、乘数与权重取第二层。`expected_sum` 遇无效位置直接返回 0，不求越界索引。
3. case 中约第 50 行零常量改成实际预装。沿用每次 start 前写满 16 个 256 位字、每字 8 个 32 位 lane 的节拍。顺序按物理 m=0…15，**不能按 2×2 组执行顺序预装**。B 和 E 都做相同预装，暂不把这段计入 `start→done`。示意逻辑如下，按新包声明调整变量名。

```systemverilog
function automatic logic [255:0] shortcut_word(input tile_t t, input int m);
    logic [255:0] data;
    logic signed [7:0] x;
    data = '0;
    if (valid_m(t,m)) begin
        for (int lane=0; lane<8; lane++) begin
            x = shortcut_q[output_idx(t,m,lane)];
            data[lane*32 +: 32] = {{24{x[7]}},x};
        end
    end
    return data;
endfunction
wire [255:0] skip_wr_data =
    skip_wr_en ? shortcut_word(active_tile, int'(skip_wr_addr)) : 256'd0;
```

4. 两处原断言必须同步改。约第 334 行检查 `skip_wr_data` 时，独立按 `skips` 的行列和 lane 核对 X。约第 550 行检查 `dut.skip_mem[post_m]` 时，按实际物理 `post_m` 检查，不能再要求全零。保留写入顺序、启动前 16 次预装、计算期间不得写 skip 的断言。每个有效位置的每个 lane 都要检查，包括捷径本身等于零的情况。
5. 在 `dut.raw_valid` 采样沿记录每个 lane 的实际 `u_post` 输入。层级 `dut.gen_lane[L].u_post` 中的 L 用 `genvar` 常量生成镜像线，再在过程循环按 lane 取数，避免动态层级索引。读出实际 `in_acc、in_bias、in_multiplier、in_skip、in_residual_en、in_relu_en`。B 的空组应看到零累加和零 skip。E 的空组没有后处理事件。`post_valid` 和同步读回分别与第二层参考核对，禁止从期望表生成观测记录。
6. 将 `DR_IDLE` 原点白名单扩到 `(12,12)`，该点 `want_mask=16'h0033、want_live=4'b0001`。保留 G10 的独立调度预测、旧数据隔离、载荷/确认、部分和、写回和读保护断言。B 和 E 均应满足 `zeroed_feed_pairs=0`、`stale_hits=0` 和 `bypass_groups=0`，E 跳过空组时不应出现空组 FEED。不得通过关闭断言绕过失败。
7. case 约第 712 行性能 CSV 原将 `conv` 写死为 1，改成 2。末尾追加 `nonzero_skip,shortcut_changes,skip_preloads`。只对有效位置统计前两项，每个 lane 只计一次。`shortcut_changes` 比较 DUT 实际最终输出和独立的 `branch_only`；`skip_preloads` 为实际接受的预装字数。
8. `check_read_guard` 不能沿用 G10 的 `x==12 → good_m=13` 通用分支。右下角 m=13 无效，conv2 的非零 lane 也与 conv1 不同。按第 4.3 节修正。

### 4.2 顶层、时序和文件

- 从 G10 顶层复制后，只保留 `baseline`（B，000）和 `full_skip`（E，111），移除 `skip_load`、`joint` 实例及对它们的计时和读回引用。`launch` 与 `completed` 都改为 `[1:0]`。B 接 `[0]`，E 从原 `[3]` 改接 `[1]`。原 `v<4` 改成 `v<2`，每次只启动一个实例。**只改循环上限会误跑 B 和 C。**
- `id<6` 改成 `id<8`。在 `case (id/2)` 补第四种情形 `3`，原点为 `(12,12)`，掩码为 `16'h0033`。仍按 `(4,4)、(4,12)、(12,4)、(12,12)` 和 `oc_base=0、248` 顺序执行。尾部参考的未知值检查和装载均改取 `tail_reference[256+oc_base+lane]`。
- 完整区域直接比较 `baseline` 和 `full_skip` 的 `elapsed` 与 `start_to_last_read`，要求相等。保留 7 个掩码和 2 个候选组译码自检。最终断言 `formal_runs == 16`、`$countones(covered) == 576`，另核对 E 完成 6 次读保护。每个点在 B、E 均完成后统计一次有效地址，避免重复计数。
- 保留 G10 的 10 ns 时钟、启动前复位和预装、`done` 后第 1 拍采样首个读地址。每拍 1 个 lane，末读以最后一次正式读地址采样为准，响应数据在原同步时序校验。G11 和 F 的首读为第 2 拍，不能把这 1 拍算成优化。读保护在所有正式响应排空后执行。
- g0={0,1,4,5}，g1={2,3,6,7}，g2={8,9,12,13}，g3={10,11,14,15}。段号 `n=16*g+4*ct+slot`，跳过后保留原号。右边界 E 依次执行 0～15 和 32～47 段，第二组从 m=8 恢复；下边界最后 m=7；右下角最后 m=5。读回仍按原物理 m 递增，不能把 g2 的数据压进 g1 地址。
- B 每次读 128 个值，含尾部参考。E 只读当次写入的有效位置。仅在 `physical_mask[m]` 有效时，按原物理地址 `m*LANES+lane` 比较 B 和 E。两组都应逐项匹配独立参考，`errors=0`，`any_overflow=0`，无 X/Z。更新 `check_tile`、`check_read_guard` 和日志中的旧标签。

### 4.3 六次读保护

每个边界点只对 E 做一次。先往本次未写的 BRAM 物理地址注入旧数据和全 1 的 lane mask，向该地址第 0 lane 发读请求，要求 `rd_accept、BRAM rd_en、out_rd_valid、out_rd_lane_valid` 全 0。紧接着读本次已写的非零值，再空一拍检查排空。仅为验证目的修改仿真存储内容，禁止改 `written_q`。合法读的值来自当前 DUT，且与上次正式响应和独立参考均一致。

| 点 (y,x,oc) | 非法 m | 合法 m | 合法 lane | 参考值 |
|---|---:|---:|---:|---:|
| (4,12,0) | 2 | 13 | 0 | 5 |
| (4,12,248) | 2 | 13 | 1 | 5 |
| (12,4,0) | 8 | 7 | 0 | 11 |
| (12,4,248) | 8 | 7 | 1 | 5 |
| (12,12,0) | 2 | 5 | 1 | 1 |
| (12,12,248) | 2 | 5 | 1 | 12 |

## 5. 周期、访问量和验收标准

以下是从装载、K 段和后处理时序推得的预期。所有原点各有两个通道组，周期预期相同。避免在 TB 中根据表格填写结果，必须由实际握手和计数器测量。

| 原点 | B 拍数 | E 拍数 | B→E 节省拍数 | B 正式读回 | E 正式读回 |
|---|---:|---:|---:|---:|---:|
| (4,4) | 45,281 | 45,281 | 0 | 128 | 128 |
| (4,12) | 45,281 | 22,641 | 22,640 | 128 | 64 |
| (12,4) | 45,281 | 22,641 | 22,640 | 128 | 64 |
| (12,12) | 45,281 | 11,321 | 33,960 | 128 | 32 |

令 n 为本次实际执行的空间组数。B 始终取 4，E 按上表从上到下依次取 4、2、2、1。两组的装载、计算、后处理各阶段使用相同的 n。

```text
激活写入字节 = 4096n               权重写入 64 位字 = 2304n
K 段 = 16n                        FEED 对数 = 4608n
LOAD = 1 + (6400 + 32)n           计算 = 304 × 16n
后处理 = 24n                      读出 lane 数 = 32n
start_to_done = LOAD + 计算 + 后处理 = 1 + 11320n
start_to_last_read = start_to_done + 32n
```

按同一 `(origin_y,origin_x,oc_base)` 将 B 与 E 配对，主指标为 `B.start_to_done − E.start_to_done` 和相对 B 的周期降幅。另列 `start_to_last_read` 差值，避免重复计入读回收益。E 的空组在装载、计算、后处理、写回及读回阶段活动计数都应为零。**B、E 都保留启动前的 16 次捷径预装**，不能声称已省去该阶段、PS 端搬运或外部 DDR 流量。

不把 8 个样本等权平均成整层收益。这里刻意提高了边界样本比例。整层需在后续实验中按 288/96/96/32 的实际位置分布连续跑 512 个 Tile 后再报告。

## 6. 运行及 Python 复核

### 6.1 Vivado 2023.2 / XSim

从 G10 Tcl 复制时统一更名，建议工程名 `p8g13a_layer31_conv2_tile`、simset `sim_p8g13a_layer31_conv2_tile`、命名空间 `::p8g13a_layer31_conv2_tile`。保留 G10 的 RTL 文件列表和 `xc7a100tcsg324-1` 行为仿真环境，仿真源按新 fixture → case → top 排列。仅当新包没有复制 `perf_t` 而选择 import 旧性能包时，才额外把旧包文件放在它前面，避免重复定义。此处与 G12 的 Zynq OOC 是两种验证环境。

- Tcl 传递 `P7F_LAYER31_DATA_DIR`、`P8G13A_M_MEM`、`P8G13A_RESULT_DIR` 三个 testplusarg。M 指向 `verification_results/p8g13a_inputs/conv1_from_g11_e.mem`。每次输出一个全新的 `reports/p8g13a_layer31_conv2_tile/<时间戳_PID>/`，禁止读取上次结果作为本次输出。
- `trace` 只遍历 `foreach instance {baseline full_skip}`。删除 G10 中专门访问 `$top/skip_load/dut/...` 的旧数据跟踪循环，保留 `$top/full_skip/guarding`。否则 `get_objects` 会因已移除实例而报错。
- 复制并更新 G10 的 `trace` 和 `archive` 过程。波形至少包含时钟、启动、原点与通道、`skip_wr_en/addr/data`、`cfg_valid_positions`、分组、装载握手、`raw_valid`、后处理 skip、写回地址、`written_q`、读使能与响应。尽量不跟踪完整大数组。设置充分的仿真看门狗并保留错误退出。
- 在 G13a 根目录运行 `python -B verification/check_p8g13a_conv2_tile.py . --ready`。它仅检查新增文件和标识符，仍需真实编译与展开。

下面命令供实现上述文件后在独立 Vivado Tcl Console 中使用。

```tcl
cd D:/resnetcnn/experiments/p8g_tile/P8G13a
source verification/setup_p8g13a_layer31_conv2_tile.tcl
launch_simulation -simset sim_p8g13a_layer31_conv2_tile -mode behavioral
::p8g13a_layer31_conv2_tile::trace
run all
close_vcd
::p8g13a_layer31_conv2_tile::archive
```

### 6.2 结果文件契约

沿用 [G10 输出目录](P8G12/reports/p8g10_layer31_tile/20261230_141548_20876)的原始 CSV 字段、数字格式与 variant 字符串。G13a 文件名改为以下六项。数值用十进制，掩码也用十进制。`variant` 只允许 `reuse_2x2`（B）和 `reuse_2x2_full_skip`（E），按点先 B 后 E。所有行都必须来自真实观测。

| 文件 | B 行数 | E 行数 | 合计（不含表头） | 要求 |
|---|---:|---:|---:|---|
| `p8g13a_tile_perf.csv` | 8 | 8 | 16 | 沿用 G10，`conv=2`，末尾追加 `nonzero_skip,shortcut_changes,skip_preloads` |
| `p8g13a_groups.csv` | 32 | 32 | 64 | 每次记录 4 个空间组，包括 E 未执行的组 |
| `p8g13a_segments.csv` | 512 | 288 | 800 | 只写真实完成的 K 段，保留原始 segment |
| `p8g13a_post_inputs.csv` | 1,024 | 576 | 1,600 | 新增，`raw_valid` 时记录后处理真实输入，每个 lane 一行 |
| `p8g13a_readback.csv` | 1,024 | 576 | 1,600 | 真实同步读响应，含地址对应的 `req_cycle`，不含计时外保护读 |
| `p8g13a_guard.csv` | 0 | 6 | 6 | 保持 G10 的非法、合法和排空字段 |

B 和 E 各有 576 个有效输出。B 还需核对 448 个尾部值。E 执行 `2 × (4+2+2+1) = 18` 个空间组，另有 14 个空组只在组表中记录跳过状态。对应的 `18 × 16 = 288` 个 K 段和 `18 × 32 = 576` 个读回值都要逐项核对。

新 post 输入表头固定如下。`in_acc` 为加偏置前的实际输入，`in_skip` 为对应物理地址的有符号 32 位值。

```text
variant,origin_y,origin_x,oc_base,m,lane,in_acc,in_bias,in_multiplier,in_skip,residual_en,relu_en
```

将完整会话保存为 `vivado_xsim.log`。所有自检通过后由顶层打印且只打印一次以下一行。不要把 Tcl 命令或手写文字当作通过证明。

```text
PASS: P8-G13a conv2 B/E 16 runs, 576 valid HWC per variant, 6 guards
```

在 PowerShell 中把示例目录改为本次实际目录后执行。

```powershell
python -B verification/check_p8g13a_conv2_tile.py . --results 'reports/p8g13a_layer31_conv2_tile/<本次目录>'
```

命令退出码 0 且出现 `PASS G13a XSim records verified` 才表示结果复核完成。脚本拒绝额外版本和混入旧版的 PASS 行，并核对六表的键唯一性、总量、精确周期、访问次数、读保护、部分和数量、后处理输入和读回数值。部分和逐值比较仍由 TB 在实际 `sum_wr_en` 时完成，另用波形抽查右边界恢复与右下角终止。脚本不能替代仿真或证明 TB 没有绕过 DUT。

## 7. 交付与停止条件

将工程改动留在 `P8G13a` 独立工作树，提供改动清单、版本、运行命令、六个原始 CSV、日志和波形路径。建议报告名 `reports/P8G13a_layer3.1.conv2_单Tile实验报告.md`。分别写清历史参考、预测、实测、差值和异常原因。首个失败应给出版本、坐标、通道、m、lane、ct、预期和实际值。若发现协议差异，保留失败证据，先定位再重跑。

**本轮结束后等待确认。** 单 Tile 通过后可做 G13b 的 conv2 整层连续运行，再做完整残差块、整网 G_BB/G_EE。若 G13a 发现计算核本身需要修改，后续须重新评估对应 OOC 和对照基线。

### 转发给实施窗口的提示词

> 请按这份 Markdown 和 Python 预检脚本，从 P8G12 的 2738987 新建或续用 P8G13a 工作树。只做 layer3.1.conv2 独立单 Tile 验证。先运行默认预检与 --prepare，使用 G11 E 的实际 conv1 读回 M 和 P7-F 的原始 identity 输入 X。P8-F C/C 只复用历史结果。保持 G9 计算 RTL 不变，适配新 fixture、case、顶层和 Tcl。只实例化 B（000）和 E（111），不跑 C、D。完成两组各 8 点共 16 次正式验证，每次独立复位，另做 6 次 E 组计时外读保护，并按脚本要求导出六份 CSV。能运行 Vivado/XSim 时完成仿真与复核，若环境不可用，明确标记待执行步骤并交付可复现命令。不要将预测写成实测，不要覆盖旧文件，不要提前开展整层或整网实验。
