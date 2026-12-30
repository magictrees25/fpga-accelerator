# P8-G6～G9 实验方案｜公平 OOC 与 2×2 无效空间组全流程跳过

**交接任务**　基于 P8G5，先做 G6 的功能回归和公平 OOC。归档后实现同一份参数化 RTL，按 G7、G8、G9 逐步调通，最后在一次仿真中依次运行 B、C、D、E。提交可复核的四组数据、波形和实验报告。模型预测与 RTL 实测分栏，禁止用模型生成实测记录。

| 阶段 | 比较 | 要隔离的因素 |
|---|---|---|
| G6a、G6b | A 为 1×4，B 为 2×2 | 固定单模式控制，先验证形状变化和功能，再比较 OOC 资源与时序 |
| G7 | B → C | 保留 64 段计算，省掉空组的激活和权重写入 |
| G8 | C → D | 进一步省掉 48 段计算及相应空确认，保留尾部后处理和读写 |
| G9 | D → E | 在计算调度相同的条件下，省掉空组后处理、输出 BRAM 写与主机读回 |
| 联合效果 | B → E | 完整方案在右下角单 Tile 的收益，另保留 B → D 便于衔接旧实验 |

**本轮只做 `layer3.1.conv1` 右下角 `(12,12,oc_base=0)`。** 保留 A 作为 G6 形状对照，不把它放进四组消融。G9 正式实验重新跑 B、C、D、E，B 需复现 G6 的 B。无需再为 G7、G8 单独交付双路、三路仿真。旧结果只作交叉检查。本轮不扩展整层、整网、conv2、第二个通道组或新增优化的 OOC。

### 四组配置与验收范围

统一 `SQUARE=1`。三个静态 bit 参数分别为 `SKIP_EMPTY_GROUP`（取消载荷）、`SKIP_EMPTY_COMPUTE`（取消 K 段）和 `SKIP_EMPTY_OUTPUT`（整组不生成输出），默认均为 0。

| 组别 / CSV 标签 | 取消载荷 | 取消 K 段 | 取消输出 | 空组处理 | 本例同步读回 |
|---|---:|---:|---:|---|---:|
| B · `reuse_2x2` | 0 | 0 | 0 | 正常装载、逐中心屏蔽、计算、后处理 | 128 |
| C · `reuse_2x2_skip` | 1 | 0 | 0 | 空确认、送零计算、后处理 | 128 |
| D · `reuse_2x2_joint` | 1 | 1 | 0 | 直接给后处理送零 INT32，再写回 | 128 |
| E · `reuse_2x2_full_skip` | 1 | 1 | 1 | 不进入该组的 LOAD、K 或 POST，也不读写该组输出 | 32 |

只允许 `000/100/110/111`，非法组合在仿真启动时报错。四路使用同一模块、端口、时钟、数据、量化规则、写入节拍和驱动程序，只有这三个开关及其对应的合法读地址集合不同。**共同验收对象是 32 个有效 HWC 值。** B/C/D 还须各验证 96 个尾部值。E 对这些地址的验收条件是没有任何写入、读取或响应。

## 1. 基线、目录与固定条件

- 工作树 `D:/resnetcnn/experiments/p8g_tile/P8G5`，编写本方案时 HEAD 为 `de7ebc4`。先记录 `git status --short` 和 `git rev-parse HEAD`。保留已有改动、未跟踪的 `reports/P8G_实验报告.md` 及所有历史报告。以下相对路径从该工作树算起。
- 建议在现有工作树只新增下列文件，或在它的独立副本中做。不要覆盖旧 RTL、TB、脚本、向量或历史 CSV。路径变更时，把实际根目录写入实验记录。
- 阅读 [G1～G5 实验报告](P8G5/reports/P8G_实验报告.md)、[G3 原始 OOC 对照](P8G5/reports/p8g3_layer31_ooc_20261229_191113/comparison.csv)、[G4 右下角记录](P8G5/reports/p8g4_layer31_tile/20261229_194405/p8g4_tile_perf.csv)。G5 整层数据可作背景，本轮单 Tile 的直接参照取 G4 中 `oc_base=0` 两行。
- 配套 [check_p8g_followup.py](check_p8g_followup.py) 只读调用原工程 `verification/check_p8g2_tile.py` 的向量校验和卷积模型。先确认原模型、P7-F 向量以及两个历史基线都能读。

```powershell
Set-Location -LiteralPath 'D:/resnetcnn/experiments/p8g_tile/P8G5'
git status --short
git rev-parse HEAD
python -B ../check_p8g_followup.py --repo .
python -B verification/check_p8g4_tile.py --results reports/p8g4_layer31_tile/20261229_194405
```

| 固定项 | 值 |
|---|---|
| 层与输入 | `layer3.1.conv1`，HWC 14×14×256，3×3，stride 1，pad 1，256 个输出通道 |
| 唯一测试点 | 输出原点 `(y,x)=(12,12)`，`oc_base=0`，通道 0～7。物理 4×4×8，逻辑有效 2×2×8。2×2 表示组内形状，整个 Tile 仍有 4 组 |
| 数据通路 | 8×8 PE，P=2，INT8 激活和权重，INT32 累加，4 个 64 通道块，`K=576`，每段 288 个 pair，沿用 `requant_branch_p8b` 五级后处理、Q24 和 ReLU |
| 运行条件 | `cfg_mode=2`，`ACT_REUSE=1`，`MASK_TAIL_CENTERS=1`，TB `FULL_LAYER=0`。启动前原样写 16 个全零 shortcut 字。保留 bias、multiplier、skip 和 mask 的全部硬件输入 |
| 参考 | `reference/p7f_layer3_1/{manifest.json,input.mem,weights.mem,biases.mem,multipliers.mem,prefix.mem,acc.mem,output.mem,tail.mem}`，只用 conv1 对应区间。禁止从任何对照组生成其他组的参考 |
| 周期 | 沿用 G4 时钟和驱动。采到 `start` 的上升沿至 `done` 置位，单独记录 5 个状态的拍数。启动前写 shortcut 和完成后的同步读回均不计入 `start_to_done`，仍需完整验证 |

## 2. 在 P8-G 的哪些文件上改

下表的文件名供直接使用。将旧模块复制到新文件时，同步改模块名、仿真顶层、Tcl 命名空间、fileset、报告路径和 PASS 文案。避免同名定义或旧输出混入。

| 现有文件 | 新增文件 | 要做的改动 |
|---|---|---|
| `rtl/fpga_system_top_p8g1_layer3_1_reuse2x2_tile.sv` | `rtl/fpga_system_top_p8g6_layer31_shape_tile.sv` | 以 G1 单模式控制为共同母版，增加静态 `SQUARE`。只借用 P8-F 的横向索引公式 |
| `tb/tb_p8g1_layer31_tile_perf.sv` 的 `p8g1_layer31_tile_case` | `tb/p8g6_layer31_tile_case.sv` | 复制 case 及所需函数，去掉旧 G1 顶层。两路均实例化同一 G6 顶层，统一层次探针 |
| `tb/tb_p8g2_layer31_tile_perf.sv` 和 `tb/tb_p8g4_layer31_tile_perf.sv` | `tb/tb_p8g6_layer31_tile_perf.sv` | G4 仅为 wrapper。改 G2 的对照逻辑，固定 1 个 case，串行启动 A、B 并逐值比对 |
| `verification/setup_p8g4_layer31_tile.tcl` | `verification/setup_p8g6_layer31_tile.tcl` | 新工程、新 simset，加载公共依赖、G6 RTL 和 TB，保留向量 plusarg |
| `verification/p8g3_layer31_ooc.tcl` | `verification/p8g6_layer31_ooc.tcl` | 同一 top 按形状独立实现两遍。沿用 G3 报告过程和失败检查 |
| 完成 G6 的四个设计与仿真文件 | 复制为下列 `p8g9` 文件 | G7～G9 共用新顶层，先调 B/C、再调 D、最后调 E。冻结 G6 文件，避免影响 OOC 证据 |

**G7～G9 共用的新增文件**

- `rtl/fpga_system_top_p8g9_layer31_shape_tile.sv`，复制 G6 顶层，增加三个静态参数、空组译码、数据保护、组选择、后处理旁路和本 Tile 已写位置记录。
- `tb/p8g9_layer31_tile_case.sv`，增加独立 K 段表、post 表、物理读地址表、逐组活动监视、地址掩码与计时。新增 `group_csv` 文件句柄。
- `tb/tb_p8g9_layer31_tile_perf.sv`，从 G6 改为四路。按 B、C、D、E 依次复位、预装、启动。每路等 `completed` 即同步读回及自检结束后再启动下一路。四路共用一个 case 定义和报告任务。
- `verification/setup_p8g9_layer31_tile.tcl`，单独工程、文件集、顶层和归档目录。若已有 G8 实现，先复制，再合并下面的调度、输出和 TB 修改，保留旧结果。

**编译依赖**　继续先编译 `tb/tb_fpga_system_top_p8f_layer3_1_tile_perf.sv` 提供的 `p8f_layer31_fixture` 和 `p8f_layer31_tile_perf` 包，再编译新 case、顶层。若保留整个旧 TB 源文件，保留其解析需要的旧 RTL 依赖，明确指定新仿真顶层。OOC 的源文件清单中只放 G3 的 `common_rtl` 和 G6 顶层，不含 TB 或旧对照顶层。

## 3. G6a｜从同一个单模式顶层生成 A、B

### 3.1 先消除旧对照中的控制差异

旧 G3 的 A 来自 `fpga_system_top_p8f_layer3_1_reuse4_tile.sv`，仍保留 projection 的 K=64/576 选择、动态清累加、后处理输入选择和 ReLU 选择。B 来自 G1，固定 K=576、每段清累加、`post_input=selected_sum`、ReLU 开启。旧报告中 B 少 102 LUT、214 FF 是两份原实现的实测差，无法单独归因于分组形状。

新 G6 从 G1 复制。保留两侧完全相同的端口、`cfg_mode` 锁存、`mode_q == WINDOW_REUSE_MODE` 的残差使能、掩码锁存、动态量化参数、shortcut RAM、输出 BRAM、4×256 bit 部分和与后处理。两边都只接受 mode 2，保留非法模式仿真断言。**不得把 mask 固定为 0033、把 skip 端口绑零或把 mode 端口裁掉再综合。** 这些常量只属于 TB 输入。

### 3.2 只改空间映射、窗口大小和地址

增加 `parameter bit SQUARE`，A 取 0，B 取 1，在 elaboration 时确定。沿用 `seq_idx={g,s}`，`g=group_id`、`s=slot_idx` 各两位。每组按 `ct=0..3`、每个 ct 按 `s=0..3` 执行。全 Tile 共 64 段，`n=16*g+4*ct+s`。物理位置 `m=4*row+col`。

| 项目 | A · 1×4 | B · 2×2 |
|---|---|---|
| `m_idx` | `seq_idx` | `{g[1],s[1],g[0],s[0]}` |
| 四组的 m 顺序 | 0,1,2,3 / 4,5,6,7 / 8,9,10,11 / 12,13,14,15 | 0,1,4,5 / 2,3,6,7 / 8,9,12,13 / 10,11,14,15 |
| 组首输出坐标，Tile 内 | `(g,0)` | `(2*(g/2),2*(g%2))`，整数除法 |
| 输入窗口 / `ACT_BYTES` | 3×6×64 / 1,152 | 4×4×64 / 1,024 |
| `window_pixel` | `6*ky + kx + s` | `4*(ky+s[1]) + kx + s[0]` |
| `act_rd_pair` 范围 | 0～575 | 0～511 |

1. `kernel_pixel=fetch_k_base[9:6]`，其行列为 `ky,kx`。实现沿用 G1 的比较加常数方式。核像素 0～2、3～5、6～8 对应 A 的 `row_gap=0,3,6`，B 为 `0,1,2`。在 5 bit 像素索引上加槽位偏移，A 为 `s`，B 为 `4*s[1]+s[0]`。两边统一 `act_rd_pair={6'b0,window_pixel,fetch_k_base[5:1]}`。仅在有效请求拍检查地址。
2. `u_activation.MAX_BYTES` 和写越界断言随 `ACT_BYTES` 改。权重每次仍写 576 个 64 bit 字。两边保留 G1 的 `LOAD→START_K→WAIT_K` 和组末 `SEND_POST→WAIT_POST`，每个 ct 的首槽装载两类数据，其他槽空确认。**G6 对全部 4 组都装载**，包括全无效组。
3. 替换 G1 末尾专对 `m=4` 和 `m=2` 的断言，G6 统一断言两条子请求均等于 `load_req && slot_idx==0`。保留其余非法写、重叠握手、地址、X 和溢出检查。原 testbench 中 `g_tile.dut` 可以保留为命名块，两侧 `actual_group` 都取 `dut.group_id`。
4. TB 用原 `expected_m`、`window_byte` 和直接 HWC 坐标推导预期值，保留逐拍 bank 地址、读响应、FEED、sum、post 和同步读检查。按物理 `(m,lane)` 比较最终结果。两个形状的段号与 m 映射不同，禁止跨形状直接逐段比较数值。

**G6a 放行**　两路分别通过独立 P7-F 自检，128 个值彼此一致，且第 8 节 A、B 所列计数和周期均复现 G4。若有偏差，先修复端口、映射或 TB 拍序，再提交 OOC。形状变化可改变 BRAM 推断，按实际结果记录，保留各自自然窗口深度。

## 4. G6b｜公平 OOC 的执行和判定

### 4.1 修改 Tcl

将 `::p8g3_ooc` 改为 `::p8g6_ooc`。原 `tops` 按变体映射两个 top，改成一个 `top` 和形状表。同步改 `run` 的变量声明、RTL 文件预检、循环及 `implement` 形参。下列片段只展示替换点。

```tcl
# namespace 内
variable top fpga_system_top_p8g6_layer31_shape_tile
variable shapes {reuse_1x4 0 reuse_2x2 1}

# run 内，预检 foreach module [concat $common_rtl $top] ...
# dict for {variant square} $shapes { ... implement $out $variant $top $square ... }
# implement {out variant top square} 内
set options [list -mode out_of_context -top $top -part $part \
    -generic ACT_REUSE=1 -generic MASK_TAIL_CENTERS=1 -generic SQUARE=$square]
::p8bc_ooc::progress $out "$variant synth_design $options"
synth_design {*}$options
```

- 固定 Vivado 2023.2、`xc7z020clg484-1`、`fpga_ai_accelerator/fpga_ai_accelerator.srcs/constrs_1/new/fpga_system_top.xdc`、`sys_clk=10.000 ns`。注意旧 G4 XSim setup 建工程用的是 `xc7a100tcsg324-1`，OOC 必须按 G3 指定器件。两边工具 build、线程、实现选项、源顺序、时序例外和约束一致。
- 两次独立 `read_verilog/read_xdc → synth_design → opt_design → place_design → route_design`，不同输出目录。每轮后 `close_project`、回工作目录，禁用增量复用，不导入另一组的 DCP。保持 G3 的失败捕获，失败也归档，严禁挑选一边的最佳结果。
- 保留 `::p8bc_ooc::check_clock`、`::p8bc_block_ooc::check_runtime_mode`、`cfg_valid_positions/skip_wr_data/skip_wr_addr/skip_wr_en` 的存在与扇出检查，并核对两边端口表和量化输入。保存两次完整综合命令、时钟、工具版本、源文件和 XDC 的 SHA-256，核对参数实际生效。G6 两轮除 `SQUARE`、变体名和输出路径外配置相同。
- 保留 `::p8bc_ooc::routed_reports`、`routed.dcp`、综合/布线后利用率、时序、路由状态和 DRC，补一份分层利用率。比较 `comparison.csv` 沿用 G3 的 11 个指标和列名，差值一律 `2×2 − 1×4`。报告附 RAMB36/18、逻辑/存储 LUT、WPWS/TPWS、各类失败端点、最差路径起止点及布线占比。

### 4.2 如何下结论

| 项目 | G3 已归档 1×4 / 2×2 | G6 两列均待测 |
|---|---|---|
| LUT / FF | 1×4 为 8,567 / 7,324。2×2 为 8,465 / 7,110 | 分别填布线后绝对值、B−A 及相对 A 的变化率 |
| DSP / BRAM Tile | 均为 96 / 7 | 核对 PE、存储推断及有无被优化掉的接口，差异需解释 |
| WNS / WHS（ns） | 1×4 为 +0.191 / +0.072。2×2 为 +0.397 / +0.132 | 报绝对裕量及差值，禁止从一次实现推导稳定 Fmax 优势 |

**公平性**看共同 RTL、参数、约束、功能等价和实际实现记录。**100 MHz 内部时序通过**另需 fully routed、路由错误和未约束内部端点均为 0，WNS/WHS/WPWS ≥ 0，TNS/THS/TPWS 和失败端点均为 0。分开报告 I/O 延迟缺失及 `HD.CLK_SRC` 等告警。G3 曾有 908 个输入和 46 个输出未设延迟，G6 重新读取。结论限单 Tile 内部路径。

若相同条件下 LUT 或 WNS 差异消失、反转，照实写。两边都完成实现且对照条件成立，即可归档后进入 G7～G9 功能试验。若其中一边时序未过，保留 FAIL 标记，G7～G9 仍可验证周期，不换算为已达频的板上时延。若工具缺失，交付脚本和具体阻塞日志，把未完成的 OOC 明确标为待测。

## 5. G7｜把只跳过装载的 C 与常规 B 接入共用顶层

### 5.1 用四个输出中心共同判定一组

只有当四个输出中心全部越界时，才算空组。空组对应的输入窗口仍可能包含非零数据。下表先看 B、C 两路，D 也使用同一套掩码。

```text
物理 m                 有效中心                 2×2 空间组号 g
 0   1   2   3          1  1  0  0               0  0  1  1
 4   5   6   7          1  1  0  0               0  0  1  1
 8   9  10  11          0  0  0  0               2  2  3  3
12  13  14  15          0  0  0  0               2  2  3  3
```

| g | 成员 m | 组掩码 | 和 `16'h0033` 相交 | B / C 的实际装载次数 | 每次窗口的 pad 字节 |
|---|---|---|---|---:|---:|
| 0 | 0,1,4,5 | `0033` | 有效 | 4 / 4 | 448 |
| 1 | 2,3,6,7 | `00CC` | 全无效 | 4 / 0 | 832 |
| 2 | 8,9,12,13 | `3300` | 全无效 | 4 / 0 | 832 |
| 3 | 10,11,14,15 | `CC00` | 全无效 | 4 / 0 | 960 |

在 `IDLE && start` 锁存 `cfg_valid_positions`。将原 `gen_tail_mask.valid_positions_q` 上移到模块级，统一命名 `mask_q`，同步更新 TB 探针并删除原先重复的锁存逻辑。保留 `valid_center_q` 在 `START_K` 取 `mask_q[m_idx]`。下方函数同时供第 6 节的下一组预判使用。

```systemverilog
function automatic logic empty_at(input logic [15:0] bits, input logic [1:0] g);
    logic [15:0] members;
    case (g)
        2'd0: members = 16'h0033;
        2'd1: members = 16'h00cc;
        2'd2: members = 16'h3300;
        2'd3: members = 16'hcc00;
        default: members = 'x;
    endcase
    empty_at = ~|(bits & members);
endfunction
assign group_empty     = empty_at(mask_q, group_id);
assign omit_group      = SKIP_EMPTY_GROUP && SQUARE && MASK_TAIL_CENTERS
                         && (mode_q == WINDOW_REUSE_MODE) && group_empty;
assign load_req        = (state == LOAD);
assign load_act_req    = load_req && (slot_idx == 0) && !omit_group;
assign load_weight_req = load_req && (slot_idx == 0) && !omit_group;
```

- 禁止直接判断 `g!=0`、`m>=某值`、首槽有效位、像素是否为零或是否出现 padding。组内只要有一个有效中心就照常装载，即使首槽越界。禁用 skip 时也记录几何上的 `group_empty`，供成对检查。
- 加一个不启动卷积的掩码函数小测试，检查 DUT 使用的同一译码逻辑。按 `live[3:0]`、bit g 代表组 g 有效，`FFFF→1111`、`3333→0101`、`00FF→0011`、`0033→0001`、`0020→0001`、`0400→1000`、`0000→0000`。`0020` 专门防止只看首槽。正式性能 CSV 仍只有右下角一个 Tile。
- 沿用 `DR_FIRST_LOAD` 在启动后把外部 mask 改为 `FFFF` 的扰动，整个 busy 期锁存值保持 `0033`。B/C 检查下一组首个 LOAD 就使用新组号，D 检查空组直接进入 SEND_POST，E 检查直接选取后续有效组或结束，无额外判定拍。

### 5.2 B、C 保留 64 段握手，防止旧 BRAM 数据进入运算

**跳过的最小单位是 (g,ct) 对应的一次激活窗口加权重装载。** 常规组的 s=1、2、3 原本就不装载。C 中实际有载荷的段号仅为 0、4、8、12。新省掉的段号为 16、20、24、28、32、36、40、44、48、52、56、60。组 1～3 的全部 48 段仍进行 K 运算和结果回写。

1. B、C 的所有段都拉起 `load_req`，等待 1 次 `load_done`。空确认沿用原 `DR_WEIGHT→DR_ACK` 的间隔。空组所有槽的两个子请求、外部两类写使能、两类内部 `bank_wr_en` 均为 0。不能让 DUT 自行确认，也不能在 TB 用清零写代替跳过。
2. **保留物理读请求和 valid 时序**。`pair_req_en`、地址、两 bank 读使能、下一拍响应、`feed_valid`、PE enable、每段第一拍清累加和管线排空都保持原样。跳过写入后 RAM 里是旧值。选用下面的保护办法，将被跳过组的两路有效数据在进 `u_kctrl` 前都置为已知零。
3. 保留 `act_pair_mem` 为原始读值，将 `u_weight.wgt_pair_packed` 输出改接新线 `wgt_pair_mem[127:0]`。在 `START_K` 锁存 `omit_group` 为 `omit_segment_q`，复位清零，持有至该段最后一次 FEED 与 `k_done`。`valid_center_q` 继续锁存当前位置有效位。仅替换原数据选择逻辑，避免多驱动。

```systemverilog
// In the masked branch. The response valid signals remain unchanged.
assign act_pair_packed = (omit_segment_q || !valid_center_q) ? 16'd0 : act_pair_mem;
assign wgt_pair_packed = omit_segment_q ? 128'd0 : wgt_pair_mem;
```

4. 已装载组继续逐拍核对 raw 激活、权重、有效 pair 和 PE 输入。跳过组只放宽 **raw 内容等于新窗口** 这一条件，继续检查地址和响应。有效 pair、`act_in_packed`、`wgt_pair_in_packed` 均要逐拍严格等于零且不含 X/Z。权重置零也要查，避免只看最终输出而漏掉保护错误。对部分有效的已装载组，单个无效槽只屏蔽激活，权重仍为真实数据。
5. 保持 `next_sum` 在 ct=0 覆写、ct>0 累加，检查复用部分和没有继承上一组数值。所有无效中心的 3 个 prefix 和最终 acc 必须为 0。每个位置照常做 bias、Q24、ReLU、写回和同步读。**无效中心的最终 INT8 可以非零**，本例 `tail.mem[0:8]` 按 Python 左闭右开取值为 `[0,2,0,2,18,15,0,29]`。12 个无效位置各核一次这 8 个值。
6. 在 C 的 48 个仅跳过载荷的段中，额外记录 raw 激活或权重有非零旧数据、而送入 PE 为零的命中数和首个例子。若碰巧完全没有非零样本，另跑同一 Tile 的仿真专用扰动测试，在跳过段将选择器前的原始响应替换成非零测试图样，保持 valid 不变。扰动不得进入正式性能 CSV 或可综合逻辑。

**G7 检查点**　两路分别比对 P7-F，确认 C 少 12 次真实装载、仍执行 64 段且全部 128 个输出一致。可在开发时先用 B/C 调试。正式结果直接取后续同轮四组数据，无需为了 G7 再单独交一轮两组仿真。

## 6. G8 和 G9 的共同 RTL 改法

### 6.1 在组入口选择执行路径

改 G9 顶层里对应原 G1 第 61～135 行的状态控制。共用一份状态机，保留原 7 个状态。D 专用的 `bypass_q` 表示“空组仍需输入零值并进行后处理”。E 从待调度集合移除全无效组，不让这些组进入任何工作状态。

```text
正常组     [LOAD → START_K → WAIT_K] × 16 → [SEND_POST → WAIT_POST] × 4
D 的空组                                     [SEND_POST → WAIT_POST] × 4
E 的空组   无状态访问，无 post，无物理输出读写
本例 D     g0 正常 → g1 送零后处理 → g2 送零后处理 → g3 送零后处理 → FINISH
本例 E     g0 正常 → 最后一个 post_write 被接受 → FINISH
```

**步骤一　选择首组和下一组。** 用第 5 节的 `empty_at` 计算四位有效组集合。B/C/D 调度四组，E 只调度包含有效中心的组。在接受启动的边沿用当拍 `cfg_valid_positions/cfg_mode`，随后只用锁存的 `mask_q/mode_q`。选择器输出 bit 2 表示有候选，低两位为原始 g，找不到候选时结束。下面的组合逻辑应替换旧的 `group_id+1` 固定选组，不能把两个选择器串成两个控制阶段。

```systemverilog
function automatic logic [3:0] active_groups(input logic [15:0] bits);
    for (int i=0; i<4; i++) active_groups[i] = !empty_at(bits, i[1:0]);
endfunction

function automatic logic [2:0] pick_group(input logic [3:0] candidates);
    if      (candidates[0]) pick_group = 3'b100;
    else if (candidates[1]) pick_group = 3'b101;
    else if (candidates[2]) pick_group = 3'b110;
    else if (candidates[3]) pick_group = 3'b111;
    else                    pick_group = 3'b000;
endfunction

logic [3:0] first_set, run_set, after_g;
logic [2:0] first_pick, next_pick;
logic bypass_q, first_bypass, next_bypass;
assign first_set  = SKIP_EMPTY_OUTPUT ? active_groups(cfg_valid_positions) : 4'hf;
assign run_set    = SKIP_EMPTY_OUTPUT ? active_groups(mask_q) : 4'hf;
assign after_g    = 4'b1110 << group_id; // g=0,1,2,3 -> 1110,1100,1000,0000
assign first_pick = pick_group(first_set);
assign next_pick  = pick_group(run_set & after_g);
assign first_bypass = SKIP_EMPTY_COMPUTE && !SKIP_EMPTY_OUTPUT
                      && (cfg_mode == WINDOW_REUSE_MODE)
                      && empty_at(cfg_valid_positions,first_pick[1:0]);
assign next_bypass  = SKIP_EMPTY_COMPUTE && !SKIP_EMPTY_OUTPUT && next_pick[2]
                      && (mode_q == WINDOW_REUSE_MODE)
                      && empty_at(mask_q,next_pick[1:0]);
```

**步骤二　修改两个状态入口。** `bypass_q` 在原复位分支清零，组内保持。`mask_q` 只有一个驱动。D 给旁路组的 `chunk_idx` 置 `LAST_CT` 只是 post 标签，不能增加 K 段、sum 写或 final 计数。E 在当前组最后一个写回握手上直接选下一有效组或结束，不能先进入空组 LOAD 再丢弃。

```systemverilog
IDLE: if (start) begin
    mode_q    <= cfg_mode;
    mask_q    <= cfg_valid_positions;
    bias_q    <= channel_bias;
    mult_q    <= channel_multiplier;
    seq_idx   <= {first_pick[1:0],2'd0};
    bypass_q  <= first_bypass;
    chunk_idx <= first_bypass ? LAST_CT : 2'd0;
    if (!first_pick[2]) state <= FINISH;
    else if (first_bypass) state <= SEND_POST;
    else state <= LOAD;
end

// LOAD, START_K, WAIT_K and SEND_POST retain the G6 transitions.
WAIT_POST: if (post_write) begin
    if (slot_idx != 2'd3) begin
        seq_idx[1:0] <= slot_idx + 2'd1;
        state <= SEND_POST;
    end else if (!next_pick[2]) begin
        bypass_q <= 1'b0;
        state <= FINISH;
    end else begin
        seq_idx   <= {next_pick[1:0],2'd0};
        bypass_q  <= next_bypass;
        chunk_idx <= next_bypass ? LAST_CT : 2'd0;
        state     <= next_bypass ? SEND_POST : LOAD;
    end
end
```

**步骤三　零值只送到后处理累加输入。** 用下列选择替换原来的 `assign post_input = selected_sum;`。保留 `selected_sum = partial_sum[slot_idx]`、`sum_wr_en = (state == WAIT_K) && k_done`、`u_kctrl.start = (state == START_K)` 和原 `post_write`。不清空 4 份部分和，不伪造 `k_done`，不借用旧 `selected_sum` 作为空组输出。

```systemverilog
assign post_input = bypass_q ? 256'd0 : selected_sum; // 8 lanes x INT32
```

- D 的 g1～g3 只执行每组 4 次 post。首次 `SEND_POST` 就要看到本组 `bypass_q=1` 和全零 `post_input`，直到对应 `post_write`。后处理仍读取原通道 bias、multiplier 和预置零的 shortcut，执行 Q24、ReLU，逐位置写回。禁止直接把 INT8 写成零或把 `tail.mem` 接到 RTL。

- g0 的 post 顺序为 `0,1,4,5`，g1 为 `2,3,6,7`，g2 为 `8,9,12,13`，g3 为 `10,11,14,15`。本例 B/C/D 写完 g3 才能结束。E 写完 g0 的 m=5 即可结束，必须等该拍 `post_valid=8'hff`、`u_output.wr_en=1` 及地址数据均正确。
- 若组内仅部分有效，仍按原组完成计算和四个物理位置输出，维持逐中心屏蔽。E 只删除全空组，不能硬编码 g0、`m<4` 或 `0033`。单测选组逻辑时，`3333` 应选 g0→g2，`00FF` 应选 g0→g1，`0400` 只选 g3，`0020` 应保留整个 g0，`0000` 不启动 K、POST 或读取。正式性能 CSV 仅记录右下角的测试点。若使用逐组扫描状态，必须将扫描拍数单列、计入总周期并说明偏差。

### 6.2 G9 的输出接口与旧 BRAM 数据保护

[旧 G5 整层测试](P8G5/tb/tb_p8g5_layer31_conv1_full.sv#L131) 只把有效中心组装进 HWC。[旧 P8-F 串联测试](P8G5/tb/tb_p8f_layer31_8tiles.sv#L279) 对图外输入补零。[output_bram.sv](P8G5/rtl/output_bram.sv#L55) 的 `mask_mem` 保存通道有效位，未写地址可能保留上个 Tile 的有效标志和旧数据。E 允许不产生这些输出，前提是主机和读接口同步遵守新的物理可读地址集合。

**区分三类掩码。** `mask_q` 表示逻辑有效中心，`emit_mask` 是本 Tile 保留组的四位置并集，`written_q` 是本 Tile 已成功写入的位置。B/C/D 的 `emit_mask=FFFF`，E 本例为 `0033`，局部有效组则可能比逻辑有效集合大。主机从已提交的配置独立推导 `emit_mask`，按物理地址读，不改写 m 编号。对下一层仍只交付逻辑有效值。

**改原 G1 第 212～218 行和读地址锁存。** 增加一份 16 bit 写入记录，在复位和新 Tile 接受 start 时清零，实际写回时置位。保持至下一次 start，不能在 FINISH 清除。四组统一接入这层读保护。下列片段中的 `rd_accept` 替换原 `u_output.rd_en(out_rd_en)` 的输入，也替换原状态机里 `if (out_rd_en) rd_lane_q <= ...` 的条件，原端口名称保持不变。

```systemverilog
logic [15:0] written_q;
logic rd_accept;
always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)                       written_q <= 16'd0;
    else if (state == IDLE && start)  written_q <= 16'd0;
    else if (post_write)              written_q[m_idx] <= 1'b1;
end
assign rd_accept = rst_n && out_rd_en && !busy && !start
                   && (out_rd_addr < 16'd16) && written_q[out_rd_addr[3:0]];
// u_output: .wr_en(post_write), .rd_en(rd_accept), .rd_valid(out_rd_valid)
// original lane FF: if (rd_accept) rd_lane_q <= out_rd_lane_sel;
assign out_rd_lane_valid = out_rd_valid && rd_mask[rd_lane_q];
```

- 保留 `post_write` 与实际 BRAM 写一致，`wr_mask=8'hff`，无效组不发起 post。禁止为了清尾部而多写零值或先发 128 次读再过滤响应。空闲时数据总线可能保持旧值，只有合法读请求对应的 valid 才允许主机消费数据。
- 保留首个读请求可在 FINISH 采样，后续在 IDLE 连续采样。旧 `out_rd_valid==prev_read_req` 检查改为对上拍已接受请求检查。正式运行还必须断言 `out_rd_en===rd_accept`，越界、重复或未写地址的请求本身即为错误，不能由门控掩盖。
- 单独做一个**不计入性能的保护测试**。同一右下角 E 完成正常读回且合法响应排空后，在复位前对已跳过的 m=2 或 m=15 发一个故意的非法读。可先在 TB 给未写物理字和 lane mask 放入非零旧值。该测试单独允许这一条负例请求，检查 `rd_accept=0`、`u_output.rd_en=0`，对应响应时隙 `out_rd_valid=0`、`out_rd_lane_valid=0`，再读 m=5 的合法 lane 应仍正确。保留独立日志，不写正式 CSV，也不得给正式计时增加状态。
- 本轮保持启动前 16 次零 shortcut 预装一致。这里“全流程”覆盖每个空组的卷积载荷、K、后处理、输出写与读。没有优化启动准备或重新设计主机接口总线。

## 7. 四组共用的 Testbench

按旧 `tb/tb_p8g1_layer31_tile_perf.sv` 的符号定位，改动写在 `tb/p8g9_layer31_tile_case.sv` 和新顶层。保留下降沿驱动、上升沿监视、watchdog、单次 start/done、X/Z、溢出、同步读延迟与 bank 地址检查。

### 7.1 用三张独立的预期顺序表驱动与监视

在 `DR_IDLE` 锁定 `active_tile` 后，用原点、14×14 边界、`expected_m` 和三个参数计算期望。不要从 DUT 请求或实际写回反推期望地址。下列为伪代码，数组上限分别为 64 段、16 个位置和 128 个读请求。

```text
N = P = R = 0
emit_mask = 0
for g = 0..3:
    live[g] = any(valid_m(active_tile, expected_m(g,s)) for s = 0..3)
    drop[g] = SKIP_EMPTY_OUTPUT && !live[g]
    direct[g] = SKIP_EMPTY_COMPUTE && !live[g] && !drop[g]
    posts_before[g] = P
    if !drop[g] && !direct[g]:
        for ct = 0..3:
            for s = 0..3:
                exec_id[N++] = 16*g + 4*ct + s
    sums_after[g] = N
    if !drop[g]:
        for s = 0..3:
            m = expected_m(g,s)
            post_order[P++] = (g,s,m)
            emit_mask[m] = 1
for m = 0..15:
    if emit_mask[m]:
        for lane = 0..7:
            read_order[R++] = (m,lane)
```

| 数组 | B、C | D | E |
|---|---|---|---|
| `exec_id` | 64 段，0～63 | 16 段，0～15 | 16 段，0～15 |
| `sums_after` | 16,32,48,64 | 16,16,16,16 | 16,16,16,16 |
| `post_order` | 16 个位置 | 16 个位置 | 4 个位置，0,1,4,5 |
| `read_order` | 128 个请求 | 128 个请求 | 32 个请求，m=0,1,4,5，各 8 lane |

物理位置 `m` 与压缩后的第几个事件是两个不同的索引。即使将来调度中间留有空组，`exec_id` 和 `post_order` 也要保留原始坐标。

### 7.2 逐处修改

| 旧 TB 位置 | 改法 |
|---|---|
| `DR_FIRST_LOAD` 约 560 行 | 本例四路 g0 都有效，首拍按 G4 等待并将外部 mask 扰动成 FFFF。后续仍按锁存的 0033 执行 |
| `DR_WAIT / DR_ACT / DR_WEIGHT / DR_ACK` 约 566～620 行 | 先检查 `drive_segment<N`，取 `n=exec_id[drive_segment]` 求 g、ct、s。首槽且（未开装载跳过或该组有效）才写激活和权重。两个驱动分支都要改。真实 ack 后才递增，D/E 无请求时绝不能补空确认 |
| monitor 约 251～324 行 | 仅在 LOAD/START_K/WAIT_K 时，先断言 `sums<N` 再取 `exec_id[sums]`。核对 g、ct、s、m 及 `posts==posts_before[g]`，检查请求、写地址、内部 bank 与 ack。禁止沿用 `posts==4*g` |
| pair 与 sum 约 326～404 行 | 每个执行段核对 288 个 pair、首次清累加和 8 个 INT32，保留 C 的送零检查。仅在 `sum_valid` 时输出一行 segments，原始段号取 n。D/E 均无被取消的 48 行 |
| post 约 406～443 行 | 先检查 `posts<P`，按 `post_order[posts]` 取 g、s、m。核对 `sums==sums_after[g]`、末 ct、`raw_valid`、数据、物理写地址、lane mask 和未重复写。每次实际写后置 `posted[m]`。D 送零只在每个 SEND_POST 检查通过后计 8 lane，不能把等待拍重复计入 |
| done 约 215 行和 `check_tile` 约 490 行 | 用 `sums=load_acks=drive_segment=N`、`posts=post_starts=P`、`posted==emit_mask` 替换固定 64 段、16 次写、所有位均为 1 的假设。`final_int32+bypass_zero_lanes=8×P`。E 的 32 个 final 已覆盖全部 post 输入 |
| `DR_READ` 与 `sample_read` 约 463、571 行 | 两处都改用 `read_order[i]`，i 为读序号。地址采样时保存实际 m、lane、周期，在原 `#2` 响应检查时写 CSV。与期望地址逐项比较，按 `readback[m*8+lane]` 存结果。保留异步变化检查。末地址条件改为 `i==R-1` |
| `DR_DRAIN/DR_CHECK` | 排空最后响应再检查。每个实际请求只接收一次响应，按 (m,lane) 做 128 位已读标记，八个 lane 齐全后才置 `read_mask[m]`。要求 `sync_reads=R`、`read_mask==posted==emit_mask`，无额外 valid |
| `padding_bytes`、跨实例比较 | 写 padding 按实际写，FEED padding 按实际段。四路仅对逻辑有效 HWC 做共同逐值比较，B/C/D 另核全部尾部。E 禁止读取或比较未产生的尾部数组元素。扩展统计使用 case 独立结构，保留 P8-F 共享 `perf_t` |

### 7.3 证明没有多做工作或泄漏旧数据

- **B/C/D/E 共用断言**　记录实际 K 请求、`array_enable`、post、BRAM 写、主机读、内部 BRAM 读和同步响应。每组计数器开跑前清零，读回排空后按 g=0..3 统一写 groups 表。后处理之前不能提前结算该组读计数。读写事件按真实地址映射到 g，2×2 下 `g={m[3],m[1]}`。主机读取时禁止用 FSM 当前组号归组，响应要用对应请求锁存的地址。
- **D 的空组**　只允许 SEND_POST、WAIT_POST，不得有装载、K 启动、读对请求、FEED、阵列使能、clear 或 sum 写。每组 4 次 post 启动、4 次写，32 个零 INT32 输入通过检查。采 g0→g1 波形，证明 `selected_sum` 的旧值未传到 `post_input`。
- **E 的空组**　busy 期间不得选中任何 `drop[g]`。独立监视从 start 至最后响应的全部事件。空组的 K、后处理启停、输出写、主机读、内部读和响应计数全部为 0。没有执行的空组也要汇总一行组级记录，禁止按预期常量伪填。发现违规保留首拍的地址、组、状态及波形后 `$fatal`。
- **数值**　32 个有效值由四路各自核对 `output.mem`，再按物理 (m,lane) 交叉比较。B/C/D 各核 96 个 `tail.mem` 结果。E 的未写位置没有输出值，不得补零或复制 D 的 tail。E 还要核对本 Tile 32 个有效 HWC 索引无遗漏、无重复。

## 8. 验收表与收益归因

A、B 的基本计数参考 G4 历史数据。以下新配置与读回时间均需实测，C/D/E 均为预测。G6 的 A/B 和四组正式数据要区分运行号。

| 每 Tile 指标 | G6 A · 1×4 | B · 2×2 常规 | C · 仅跳装载 | D · 联合跳过 | E · 全流程跳过 |
|---|---:|---:|---:|---:|---:|
| 实际 K 段 / 跳过 K 段 | 64 / 0 | 64 / 0 | 64 / 0 | 16 / 48 | 16 / 48 |
| `load_acks / empty_acks` | 64 / 48 | 64 / 48 | 64 / 60 | 16 / 12 | 16 / 12 |
| `act_loads / weight_loads` | 16 / 16 | 16 / 16 | 4 / 4 | 4 / 4 | 4 / 4 |
| `activation_writes8` | 18,432 | 16,384 | 4,096 | 4,096 | 4,096 |
| `pad_write8`，含于上一行 | 13,824 | 12,288 | 1,792 | 1,792 | 1,792 |
| `weight_writes64`，单位为字 | 9,216 | 9,216 | 2,304 | 2,304 | 2,304 |
| `pair_req` 和 `pair_FEED` 各自 | 18,432 | 18,432 | 18,432 | 4,608 | 4,608 |
| `pad_feed8`，实际 FEED 中的填充字节 | 30,464 | 30,464 | 30,464 | 2,816 | 2,816 |
| `prefix_int32 / final_int32` | 384 / 128 | 384 / 128 | 384 / 128 | 96 / 32 | 96 / 32 |
| `zeroed_feed_pairs`，仅 C 的保护操作 | — | 0 | 13,824 | 0 | 0 |
| `bypass_groups / bypass_zero_lanes` | — | 0 / 0 | 0 / 0 | 3 / 96 | 0 / 0 |
| `skipped_groups`，完全不调度 | — | 0 | 0 | 0 | 3 |
| 输出 BRAM 字写次数 | 16 | 16 | 16 | 16 | 4 |
| `post_values / sync_int8_reads` | 128 / 128 | 128 / 128 | 128 / 128 | 128 / 128 | 32 / 32 |
| `valid_reads / tail_reads` | 32 / 96 | 32 / 96 | 32 / 96 | 32 / 96 | 32 / 0 |
| `load_cycles` | 27,777 | 25,729 | 6,529 | 6,433 | 6,433 |
| `start_k_cycles / wait_k_cycles` | 64 / 19,392 | 64 / 19,392 | 64 / 19,392 | 16 / 4,848 | 16 / 4,848 |
| `send_post_cycles / wait_post_cycles` | 16 / 80 | 16 / 80 | 16 / 80 | 16 / 80 | 4 / 20 |
| **`start_to_done`** | **47,329** | **45,281** | **26,081** | **11,393** | **11,321** |
| **`start_to_last_read`** | — | **45,409** | **26,209** | **11,521** | **11,353** |
| `errors` | 0 | 0 | 0 | 0 | 0 |

### 8.1 两种计时边界

- `start_to_done` 沿用 G4。用 start 采样边沿至 done 置位时间差，必须等于五阶段实测拍数之和。无需加一次独立写回耗时，`post_write` 已在 WAIT_POST 的末拍发生。
- `start_to_last_read` 用旧 `accepted` 和 `last_read_edge`，计算 `(last_read_edge−accepted)/CLOCK_PERIOD`。`last_read_edge` 在最后一次实际读地址采样的上升沿记录，先于 `#2` 数据检查。每行读回的 `req_cycle` 同样是实际地址采样时间减 `accepted` 后换算的周期。四路均为 `FULL_LAYER=0`，首请求在 done 后 1 拍，连续每拍 1 个，末地址在 done 后 R 拍。最后仍检查响应，但不把 `#2`、DR_DRAIN 或日志开销加入周期。
- N 是实际 K 段数，P 是实际 post 位置数，R 是实际读回 lane 数。固定驱动下预期如下，计数器必须采集事件，不得按公式赋值。

```text
LOAD = activation_writes8 + weight_writes64 + 2*N + 1
K    = N + 303*N
POST = P + 5*P
start_to_done      = LOAD + K + POST
start_to_last_read = start_to_done + R
E = (4096+2304+2*16+1) + 16*304 + 4*6 = 11,321
E 到最后读地址采样 = 11,321 + 32 = 11,353
```

| 比较 | 省 LOAD | 省 K | 省 POST | `start_to_done` 节省 | 周期降幅 | 加速比 | 含读地址采样节省 |
|---|---:|---:|---:|---:|---:|---:|---:|
| G6 A → B | 2,048 | 0 | 0 | 2,048 | 4.33% | 1.045× | — |
| G7 B → C | 19,200 | 0 | 0 | 19,200 | 42.40% | 1.736× | 19,200 |
| G8 C → D | 96 | 14,592 | 0 | 14,688 | 56.32% | 2.289× | 14,688 |
| G8 B → D | 19,296 | 14,592 | 0 | 33,888 | 74.84% | 3.974× | 33,888 |
| G9 D → E | 0 | 0 | 72 | 72 | 0.63% | 1.006× | 168 |
| G9 B → E | 19,296 | 14,592 | 72 | 33,960 | 75.00% | 约 4.000× | 34,056 |

- B→C 省去 12 次成对装载。激活少写 12,288 字节，权重少写 6,912 个 64 bit 字。写端口载荷减少 `12,288+6,912×8=67,584 B`，串行写时间减少 `12,288+6,912=19,200` 拍。省下的激活中 10,496 B 是几何补零，另有 1,792 B 在图像内。
- C→D 两类写入总量相同。D 跳过 48 段，少 `48×304=14,592` 拍 K 调度，另省 `48×2=96` 拍空握手。保留全部 post，不能把 14,688 拍都归于 PE 计算。逐级降幅的分母不同，不能直接相加。
- D→E 保持 16 段计算和 4 次实际装载。少 12 次输出字写入，后处理节省 `12×6=72` 拍。另少 96 次同步读，所以到最后读地址的节省为 `72+96=168` 拍。输出字为 8×32 bit，单 lane 读与逻辑 INT8 值按各自单位统计，均不可直接折算成 DDR 流量。
- B、C 的 4 个有效中心共使用 `(9+6+6+4)×256=6,400` 个按输出逐 tap 计的图内激活。D/E 仍使用这些激活。B、C 的 `pad_feed8=18,432×2−6,400=30,464`，D/E 为 `4,608×2−6,400=2,816`。按坐标判定 padding，禁止按数值为零判定。
- 实测逐组检查 `Δ总拍数=Δ激活写次数+Δ权重字写次数+2×Δ确认次数+304×Δ实际段数+ΔPOST`。若存在新状态、额外等待或偏差，保留原始数据，列出各阶段残差和首个异常波形。实测可不同于模型，须解释差额并单列结论。不能修改计数或参考向量来消除差额。

## 9. 运行入口、数据格式与复核

### 9.1 仿真与 OOC

以下命令等新增 RTL、TB 和 Tcl 完成后使用。G6、G9 仿真各用独立的 Vivado 会话，setup 只建工程，仍需执行行为仿真。建议新脚本明确返回 simset 名，并打印实际 run 目录，分别使用 `sim_p8g6_layer31_tile`、`sim_p8g9_layer31_tile`。保留 `P7F_LAYER31_DATA_DIR` 和 `xsim.simulate.runtime=0ns`，在 Tcl 控制台执行至 TB 主动结束。

```tcl
cd D:/resnetcnn/experiments/p8g_tile/P8G5
set sim [source verification/setup_p8g6_layer31_tile.tcl]
launch_simulation -simset $sim -mode behavioral
run all
```

G6a 日志出现本轮唯一 PASS、无 fatal/超时，检查并归档 CSV 后，再在已配置 Vivado 2023.2 的 PowerShell 运行 G6b。这里 `$ooc` 必须为新目录，由 Tcl 创建。

```powershell
$repo = (Resolve-Path 'D:/resnetcnn/experiments/p8g_tile/P8G5').Path
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
$work = Join-Path $repo "verification_results/g6_ooc_batch_$stamp"
$ooc = Join-Path $repo "reports/p8g6_layer31_ooc_$stamp"
New-Item -ItemType Directory -Path $work -ErrorAction Stop | Out-Null
Push-Location -LiteralPath $work
try {
    vivado -mode batch -notrace -source "$repo/verification/p8g6_layer31_ooc.tcl" -tclargs "$ooc"
    if ($LASTEXITCODE -ne 0) { throw "G6 OOC failed. Inspect $work and $ooc" }
} finally {
    Pop-Location
}
python -B "$repo/../check_p8g_followup.py" --repo "$repo" --ooc "$ooc/comparison.csv"
```

完成 G6 归档后开发 G7～G9。独立会话执行以下 Tcl，确认顶层打印了四组参数、同一原点、掩码、参考路径和 B/C/D/E 四个完成标记。仅当四路自检和逐值交叉比较均通过后，打印唯一总 PASS 并结束。保留实际有输出的 Vivado 会话日志，旧 G4 的 `simulate.log` 曾为空。

```tcl
cd D:/resnetcnn/experiments/p8g_tile/P8G5
set sim [source verification/setup_p8g9_layer31_tile.tcl]
launch_simulation -simset $sim -mode behavioral
run all
```

### 9.2 CSV 交付约定

分别归档到 `reports/p8g6_layer31_tile/<run_id>/` 与 `reports/p8g9_layer31_tile/<run_id>/`。UTF-8、十进制整数，行数不含表头。一个变体一个 Tile，只保留本次运行数据，不能拼接不同版本。

**G6**　前缀 `p8g6_`，变体 `reuse_1x4` 和 `reuse_2x2`，严格沿用 G4 的 `tile_perf.csv`、`segments.csv`、`readback.csv` 原列，三表分别为 2、128、256 行。OOC 使用第 4 节的 `comparison.csv`。

**G7～G9 正式四组**　所有文件前缀用 `p8g9_`。下面代码块中的四行按表格顺序分别对应四个 CSV 的表头。保持大小写一致，`variant` 用开头配置表的完整标签。

| 文件 | 行数 | 内容 |
|---|---:|---|
| `p8g9_tile_perf.csv` | 4 | B/C/D/E 各 1 行。实测事件、参数、五阶段、可读掩码和两个时间边界 |
| `p8g9_segments.csv` | 160 | 64+64+16+16，按真实 sum 写事件，保留原始段号，无占位行 |
| `p8g9_groups.csv` | 16 | 四个变体各 4 行，g=0..3。包括 E 中没有被调度的 3 组 |
| `p8g9_readback.csv` | 416 | 128+128+128+32，实际同步响应顺序。E 保留 m=0,1,4,5，每位置 lane=0..7 |

```csv
variant,conv,origin_y,origin_x,oc_base,pipelined_post,start_to_done,load_acks,act_loads,weight_loads,weight_writes64,activation_writes8,pad_write8,pair_req,pair_FEED,pad_feed8,prefix_int32,final_int32,post_values,sync_int8_reads,errors,empty_acks,load_cycles,start_k_cycles,wait_k_cycles,send_post_cycles,wait_post_cycles,valid_reads,tail_reads,logical_masked_nonzero8,skipped_loads,zeroed_feed_pairs,skip_load_en,skip_compute_en,bypass_groups,skipped_segments,bypass_zero_lanes,skip_output_en,skipped_groups,posted_mask,read_mask,start_to_last_read
variant,origin_y,origin_x,oc_base,segment,group_id,ct,slot,m,activation_writes8,weight_writes64,pair_FEED,group_empty,skip_payload,zeroed_feed_pairs
variant,origin_y,origin_x,oc_base,group_id,group_empty,bypass_compute,load_cycles,load_acks,activation_writes8,weight_writes64,k_starts,pair_req,pair_FEED,array_enable_cycles,sum_writes,post_starts,post_writes,bypass_zero_lanes,illegal_activity,skip_entire,read_reqs,bram_reads,read_responses
variant,origin_y,origin_x,oc_base,m,lane,value,req_cycle
```

**字段口径**

- `skip_load_en/skip_compute_en/skip_output_en` 记录三个静态开关。`group_empty` 记录几何属性。`bypass_compute` 表示实际仅送零后处理，只有 D 的 g1～g3 为 1。`skip_entire` 表示完全未调度，只有 E 的 g1～g3 为 1。通过选择器跳转及 busy 期间的逐组访问记录交叉验证。两者互斥，分别求和得到 `bypass_groups` 和 `skipped_groups`。
- `skipped_segments=64−实际 sum 写次数=16×(bypass_groups+skipped_groups)`。B/C/D/E 分别为 0/0/48/48。`bypass_zero_lanes` 只记录实际送给 post 并检查通过的旁路 lane，四路为 0/0/96/0。
- `skip_payload` 只记真实执行段中取消载荷的首槽，段表该列求和为 0/12/0/0。总表 `skipped_loads=16−act_loads=sum(skip_payload)+4×(bypass_groups+skipped_groups)`，四路为 0/12/12/12。`zeroed_feed_pairs` 只统计 C 实际触发且验证成功的零值保护。
- `logical_masked_nonzero8` 是参考量，计时外用 `raw_activation` 枚举完整 16 个中心、4 个 ct、576 个 K 元素，统计无效中心原本会读到的非零输入，四路均为 1,321。不得因此增加 D/E 的真实事件数。
- `k_starts` 采 `u_kctrl.start`，`sum_writes` 采 `sum_wr_en`，`post_starts/post_writes` 采 `raw_valid` 和 `u_output.wr_en`。`array_enable_cycles` 采 `array_enable`，每段 1 拍 CLEAR、288 拍 FEED 和 13 拍 DRAIN，共 302 拍。正常计算组有 16 次 K 启动、4,608 个 FEED、4,832 拍阵列使能、16 次 sum 写。四路 g0 的 LOAD 均为 6,433 拍，g1～g3 各组的 LOAD 分别为 B 6,432、C 32、D 0、E 0 拍。
- `read_reqs`、`bram_reads`、`read_responses` 分别采实际主机请求、内部 `u_output.rd_en`、有效同步响应。每个输出组应为 32/32/32，E 的空组为 0/0/0。`illegal_activity` 为 0。`posted_mask` 按实际 BRAM 写地址置位，`read_mask` 按八个不同 lane 成功返回的地址置位。两字段均用十进制，B/C/D 为 65535，E 为 51。不要把十六进制字符串 0033 当作十进制写入 CSV。
- `req_cycle` 与 `start_to_last_read` 含义见第 8.1 节。末行 `req_cycle` 必须等于对应变体的 `start_to_last_read`。预期 D 的首末请求为 11,394 和 11,521，E 为 11,322 和 11,353。

### 9.3 Python 复核

从 P8G5 根目录运行。先完成第 1 节预检，替换下方真实归档目录。三项可以分开执行或合并执行。

```powershell
python -B ../check_p8g_followup.py --repo . --g6 "reports/p8g6_layer31_tile/<G6运行号>"
python -B ../check_p8g_followup.py --repo . --ooc "reports/p8g6_layer31_ooc_<OOC运行号>/comparison.csv"
python -B ../check_p8g_followup.py --repo . --g9 "reports/p8g9_layer31_tile/<四组运行号>"
```

正式四组只需 `--g9`，脚本仍兼容 `--g7` 和 `--g8` 的旧双路与三路表。`--g9` 核对 B/C/D/E 参数、逐段事件、每组活动、有效地址、逐值输出、读请求周期及阶段差值。`MODEL ONLY` 只是参考预测。脚本不能替代 RTL 断言、旧数据保护测试或运行日志。`--ooc` 只能检查汇总算术，须另核实现版本、原始时序和公平条件。

## 10. 交付与论文口径

交回 `reports/P8G6_G7_G8_G9_实验报告.md`。按 G6 功能、G6 公平 OOC、G7 装载、G8 计算、G9 输出与旧数据保护逐项标明状态。附源码、参数、版本、命令、日志、四张 CSV、Python 检查和波形。失败时给出首个异常变体、组号、逻辑段、物理地址、lane、期望和实际值。

1. 第一张主表报告 G6 的 A/B 布线后资源与时序。第二张主表列四组的五阶段、启动到 done、启动到最后读地址、写入次数、实际计算量、输出读写与数值覆盖，列 B→C、C→D、D→E 和 B→E 的差值及预测残差。
2. 波形按 g0 的 m=5 最后一次 post 写对齐，展示 B 的下一次装载、C 的空确认和送零计算、D 的送零后处理、E 的 FINISH 及随后 32 次合法读取。另附误读已跳过地址时没有 BRAM 读使能和有效响应的测试日志。
3. E 的输出约定要求主机按掩码取数。本轮证明的范围是单 Tile 的有效值等价和无效组无输出访问，不能声称原固定 128 次读回接口完全兼容。B→E 约 75% 为此右下角的模型预测，不能外推整层、整网、板上频率、DDR 或能耗。G6 的 OOC 只代表基础形状，新增选择、掩码和保护逻辑的硬件代价留待后续测量。
