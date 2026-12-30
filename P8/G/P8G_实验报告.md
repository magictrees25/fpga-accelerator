# P8-G 实验报告｜ResNet-18 layer3.1.conv1 的 1×4 与 2×2 联合复用对照

> 归档说明　形状的硬件代价请查 [G6b 同一 RTL 公平对照](https://github.com/magictrees25/fpga-accelerator/blob/f221b369afd09c575d941c07e8ddc96fde2f940d/reports/p8g6_layer31_ooc_20261229_233551_183/README.md)。下文 G3 保留早期实现的结果。

**实验日期**　2026 年 12 月 29 日  
**实验范围**　P8-G1 至 P8-G5，覆盖单 Tile、边界尾块、独立综合与布局布线，以及 `layer3.1.conv1` 整层仿真。

## 1. 结论

将四个输出位置从横向 1×4 改为 2×2 后，**每个 Tile 少写 2,048 字节，正好节省 2,048 拍**。整层的 512 个 Tile 逐一配对，全部得到相同的节省量。周期差全部来自装载阶段 `LOAD`。

| 整层 VCS 实测指标 | 1×4 | 2×2 | 降幅 |
|---|---:|---:|---:|
| 片上激活写入（字节） | 9,437,184 | 8,388,608 | 11.111111% |
| 各 Tile 从启动到完成的周期之和（拍） | 24,232,448 | 23,183,872 | 4.327157% |
| 首次启动到最后一次读回（拍） | 24,309,227 | 23,260,651 | 4.313490% |

两种调度的 50,176 个有效输出和 15,360 个尾部读回值逐项相同，均与参考向量一致。2×2 单 Tile 在 `xc7z020clg484-1` 上通过 100 MHz 内部时序检查，最差建立裕量为 +0.397 ns。

**设计选择**　对于本次验证的 `layer3.1.conv1`，建议固定使用 2×2。完整区域和三种尾块均获得相同的周期收益，当前数据支持统一调度。

[整层周期汇总](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_layer31_conv1_full_cycles.csv) · [VCS 日志](G5_conv1_full/sim.log) · [OOC 对照表](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g3_layer31_ooc_20261229_191113/comparison.csv)

## 2. 实验设计

### 2.1 对照条件

以 P8-F 的 1×4 权重与激活窗口联合复用实现为基线，新增独立的 2×2 RTL。两组使用相同的参考向量、计算阵列、权重、后处理和主机写入节拍。

| 项目 | 共同设置 |
|---|---|
| 卷积层 | `layer3.1.conv1`，输入和输出均为 14×14×256，按 HWC 排列 |
| 卷积参数 | 3×3 卷积核，步长 1，补零 1 |
| 输出 Tile | 4×4 个物理位置，8 个输出通道，共 128 个读回值 |
| 计算阵列 | 8×8 PE，P=2，INT8 激活与权重，INT32 累加 |
| 输入通道 | 256 通道分 4 批，每批 64 通道，每个位置每批计算 K=576 |
| 后处理 | 五级 `requant_branch_p8b`，偏置、Q24 量化、ReLU 与钳位，捷径输入置零 |
| 装载接口 | 先写激活，再写权重。每拍写 1 字节激活或 1 个 64 位权重字 |
| 时钟 | 仿真周期 10 ns，OOC 约束 100 MHz |

整层沿高度和宽度各取 4 个起点（0、4、8、12），每个空间起点运行 32 个输出通道组。每种调度共运行 4 × 4 × 32 = 512 个 Tile。

G1 实验方案（本地设计资料） · [P7-F 向量清单](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reference/p7f_layer3_1/manifest.json) · [1×4 RTL](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/rtl/fpga_system_top_p8f_layer3_1_reuse4_tile.sv) · [2×2 RTL](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/rtl/fpga_system_top_p8g1_layer3_1_reuse2x2_tile.sv)

### 2.2 为什么 2×2 能减少写入

两种方案都把 16 个输出位置分成 4 组。每组的 4 个位置共用同一批权重和激活窗口。物理位置按行优先编号，左上角为 0，右下角为 15。

```text
  0   1   2   3
  4   5   6   7
  8   9  10  11
 12  13  14  15
```

| 空间组 | 1×4 的位置顺序 | 2×2 的位置顺序 |
|---|---|---|
| 0 | 0、1、2、3 | 0、1、4、5 |
| 1 | 4、5、6、7 | 2、3、6、7 |
| 2 | 8、9、10、11 | 8、9、12、13 |
| 3 | 12、13、14、15 | 10、11、14、15 |

步长为 1 时，四个横向相邻的输出需要 3×6 个输入像素。排成 2×2 后，四个输出需要 4×4 个输入像素。每个像素在一批中占 64 字节。

| 每次有效装载 | 1×4 | 2×2 |
|---|---:|---:|
| 输入窗口 | 3×6×64 | 4×4×64 |
| 激活写入（字节） | 1,152 | 1,024 |
| 权重写入（64 位字） | 576 | 576 |

每个 Tile 有 4 个空间组和 4 批输入通道，共 16 次有效装载。每次少写 128 字节，合计少写 16 × 128 = 2,048 字节。每次装载后，组内其余三个位置复用已写入的数据，保留空确认。

2×2 将物理位置与组内槽号分开。以第一组为例，位置 4 是第 3 个槽，继续复用窗口。位置 2 是第二组的第 1 个槽，必须重新装载。后处理按物理位置写回，读出时仍按位置 0–15、通道 0–7 排列。

### 2.3 验证方法

- **功能检查**　Testbench 逐段检查装载地址、双元素请求、送入 PE 的数据、INT32 部分和、最终累加、后处理及同步读回。两组独立与 P7-F 参考值比较，再按物理位置和通道逐项互比。
- **边界处理**　P8-G1 左上角的 16 个中心全部有效。P8-G2、P8-G4 和 P8-G5 启用物理位置掩码。越界中心的激活在送入 PE 前置零，累加结果为零，后处理仍使用对应通道的偏置与量化参数。尾部读回按 `tail.mem` 校验。
- **计时**　单 Tile 从采到 `start` 的上升沿计至 `done` 置位。整层另计每组首次启动至最后一次同步读地址采样的周期，包含 Tile 间准备和读回。
- **独立复核**　Python 读取原始 CSV，按原点、输出通道组和调度配对，复算各阶段周期、读回值及整层覆盖。仿真是否通过以运行日志中的 RTL 自检结果为准。

[共享测试驱动](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/tb/tb_p8g1_layer31_tile_perf.sv) · [整层 Testbench](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/tb/tb_p8g5_layer31_conv1_full.sv) · [整层复核脚本](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/verification/check_p8g5_layer31_full.py)

## 3. 单 Tile 实测与边界验证

P8-G1、P8-G2 和 P8-G4 使用 Vivado/XSim 2023.2，Build 4029153，仿真工程器件为 `xc7a100tcsg324-1`。各组均在同一仿真顶层中依次运行 1×4 和 2×2。

### 3.1 P8-G1 左上角单 Tile

原点为 (0, 0)，输出通道为 0–7。两组各完成 64 段计算、16 次有效装载和 48 次空确认。所有 128 个读回值均与参考输出一致。

| 实测指标 | 1×4 | 2×2 | 1×4 减 2×2 |
|---|---:|---:|---:|
| 激活写入（字节） | 18,432 | 16,384 | 2,048 |
| 其中几何补零（字节） | 4,352 | 3,840 | 512 |
| 其中有效区域写入（字节） | 14,080 | 12,544 | 1,536 |
| 权重写入（64 位字） | 9,216 | 9,216 | 0 |
| 双元素请求 / FEED | 18,432 / 18,432 | 18,432 / 18,432 | 0 / 0 |
| FEED 中的补零（字节） | 5,888 | 5,888 | 0 |
| 中间部分和 / 最终累加（INT32 项） | 384 / 128 | 384 / 128 | 0 / 0 |
| LOAD（拍） | 27,777 | 25,729 | 2,048 |
| START_K（拍） | 64 | 64 | 0 |
| WAIT_K（拍） | 19,392 | 19,392 | 0 |
| SEND_POST（拍） | 16 | 16 | 0 |
| WAIT_POST（拍） | 80 | 80 | 0 |
| **启动到完成（拍）** | **47,329** | **45,281** | **2,048** |

单 Tile 周期下降 **4.327157%**，加速比为 **1.045229×**。窗口中的补零写入减少了 512 字节，但每个输出中心对应的卷积取样保持一致，所以 FEED 中的补零都为 5,888 字节。

[单 Tile 性能表](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g1_layer31_tile/20261229_132039/p8g1_tile_perf.csv) · [逐段记录](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g1_layer31_tile/20261229_132039/p8g1_segments.csv) · [读回值](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g1_layer31_tile/20261229_132039/p8g1_readback.csv)

### 3.2 P8-G2 与 P8-G4 边界实验

每个原点分别测试输出通道 0–7 和 248–255。表中每行的计数对应一个通道组，同一原点的首末组结果相同。掩码按物理位置编号，每个置位的比特对应一个有效中心。

| 阶段与位置 | 原点 (y, x) | 掩码 | 有效 / 尾部读回 | 几何补零写入 1×4 / 2×2（字节） | FEED 补零（字节） | 每组节省（拍） |
|---|---|---|---:|---:|---:|---:|
| G2 内部 | (4, 4) | `ffff` | 128 / 0 | 0 / 0 | 0 | 2,048 |
| G2 右侧 | (4, 12) | `3333` | 64 / 64 | 9,216 / 8,192 | 21,504 | 2,048 |
| G2 底部 | (12, 4) | `00ff` | 64 / 64 | 9,216 / 8,192 | 21,504 | 2,048 |
| G4 右下角 | (12, 12) | `0033` | 32 / 96 | 13,824 / 12,288 | 30,464 | 2,048 |

右下角只有位置 0、1、4、5 有效。每个通道组中，2×2 少写的 2,048 字节包含 1,536 字节几何补零和 512 字节有效区域数据。右侧、底部和右下角分别屏蔽了 1,495、1,456 和 1,321 个来自有效图像区域的非零激活字节。两种调度的屏蔽计数一致。

六组 G2 和两组 G4 对照全部通过。每组的 `LOAD` 均减少 2,048 拍，其余四个阶段逐项等拍。边界位置改变了写入数据中补零的比例，固定窗口的总写入量仍保持一致。

[G2 性能表](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g2_layer31_tile/20261229_140038/p8g2_tile_perf.csv) · [G4 性能表](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g4_layer31_tile/20261229_194405/p8g4_tile_perf.csv)

## 4. P8-G3 单 Tile 资源与时序

采用 Vivado 2023.2 在 `xc7z020clg484-1` 上分别执行独立综合、优化、布局和布线（OOC）。两组均启用权重与激活复用以及尾部掩码，内部时钟 `sys_clk` 约束为 10.000 ns。

| 布线后实测指标 | 1×4 | 2×2 | 2×2 相对 1×4 的变化 |
|---|---:|---:|---:|
| LUT | 8,567 | 8,465 | −102（−1.19%） |
| FF | 7,324 | 7,110 | −214（−2.92%） |
| DSP | 96 | 96 | 0 |
| BRAM Tile | 7 | 7 | 0 |
| 最差建立裕量 WNS（ns） | +0.191 | +0.397 | +0.206 |
| 总负建立裕量 TNS（ns） | 0.000 | 0.000 | 0.000 |
| 最差保持裕量 WHS（ns） | +0.072 | +0.132 | +0.060 |
| 总负保持裕量 THS（ns） | 0.000 | 0.000 | 0.000 |
| 最差脉宽裕量 WPWS（ns） | +3.750 | +3.750 | 0.000 |
| 未约束内部端点 / 布线错误 | 0 / 0 | 0 / 0 | 0 / 0 |

两组均完成全部布线，建立、保持和脉宽检查的失败端点均为 0。2×2 的激活窗口逻辑容量从 1,152 字节降至 1,024 字节，两种实现均占用 6 个 RAMB36E1 和 2 个 RAMB18E1。

1×4 的最差建立路径从 K 控制器的清累加信号到 PE 累加寄存器，数据路径延迟为 9.787 ns。2×2 的最差建立路径位于后处理流水线，数据路径延迟为 9.350 ns，其中布线占 8.832 ns（94.46%），使能网络扇出为 777。

**时序范围**　两组内部路径均满足 100 MHz。OOC 报告中有 908 个输入端口和 46 个输出端口未设置 I/O 延迟。顶层集成后需结合实际时钟源和接口约束重新检查。

[1×4 资源](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g3_layer31_ooc_20261229_191113/reuse_1x4/routed_utilization.rpt) · [2×2 资源](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g3_layer31_ooc_20261229_191113/reuse_2x2/routed_utilization.rpt) · [1×4 时序](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g3_layer31_ooc_20261229_191113/reuse_1x4/routed_timing.rpt) · [2×2 时序](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g3_layer31_ooc_20261229_191113/reuse_2x2/routed_timing.rpt) · [2×2 最差建立路径](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g3_layer31_ooc_20261229_191113/reuse_2x2/setup_paths.rpt)

## 5. P8-G5 整层实测

Linux 服务器使用 Synopsys VCS L-2016.06_Full64，在同一次仿真中依次完成两种调度的整层运行。每组连续处理 512 个 Tile，按空间位置和输出通道组顺序推进。日志记录的仿真 CPU 时间为 183.450 秒。

### 5.1 全部输出与尾块覆盖

| 掩码 | Tile 数 | 有效读回 | 尾部读回 | 节省拍数 |
|---|---:|---:|---:|---:|
| `ffff` 完整位置 | 288 | 36,864 | 0 | 589,824 |
| `3333` 右侧 | 96 | 6,144 | 6,144 | 196,608 |
| `00ff` 底部 | 96 | 6,144 | 6,144 | 196,608 |
| `0033` 右下角 | 32 | 1,024 | 3,072 | 65,536 |
| **合计** | **512** | **50,176** | **15,360** | **1,048,576** |

每组校验 196,608 项中间 INT32 部分和、65,536 项最终累加和 65,536 项后处理输出。有效读回按 HWC 重组后，所有索引各出现一次，逐项匹配 `output.mem`。尾部读回逐项匹配 `tail.mem`。两组错误数均为 0。

### 5.2 写入与阶段周期

| 整层实测指标 | 1×4 | 2×2 | 1×4 减 2×2 |
|---|---:|---:|---:|
| 激活写入（字节） | 9,437,184 | 8,388,608 | 1,048,576 |
| 其中几何补零（字节） | 2,719,744 | 2,416,640 | 303,104 |
| 其中有效区域写入（字节） | 6,717,440 | 5,971,968 | 745,472 |
| 权重写入（64 位字） | 4,718,592 | 4,718,592 | 0 |
| 双元素 FEED 次数 | 9,437,184 | 9,437,184 | 0 |
| FEED 补零（字节） | 5,767,168 | 5,767,168 | 0 |
| LOAD（拍） | 14,221,824 | 13,173,248 | 1,048,576 |
| START_K（拍） | 32,768 | 32,768 | 0 |
| WAIT_K（拍） | 9,928,704 | 9,928,704 | 0 |
| SEND_POST（拍） | 8,192 | 8,192 | 0 |
| WAIT_POST（拍） | 40,960 | 40,960 | 0 |
| **各 Tile 启动到完成之和（拍）** | **24,232,448** | **23,183,872** | **1,048,576** |

两组各有 8,192 次有效装载。逐段配对后，每次有效装载均少写 128 字节，48 次空确认在每个 Tile 中都保留。整层少写的字节中，745,472 字节来自有效区域，占 71.09%。

### 5.3 计入读回与调度后的收益

两种调度都在每个 Tile 的 `done` 之后 129 拍采样最后一次读地址。从该地址采样到下一次启动的间隔均为 21 拍。整层的这部分开销为：

```text
512 × 129 + 511 × 21 = 76,779 拍
```

| 计时口径 | 1×4（拍） | 2×2（拍） | 节省（拍） | 降幅 | 加速比 |
|---|---:|---:|---:|---:|---:|
| 各 Tile 启动到完成之和 | 24,232,448 | 23,183,872 | 1,048,576 | 4.327157% | 1.045229× |
| 首次启动到最后一次读回 | 24,309,227 | 23,260,651 | 1,048,576 | 4.313490% | 1.045079× |

读回和调度开销相等，因此两种计时口径的绝对节省量一致。按 10 ns 时钟换算，整层首次启动到最后读回的仿真时间从 243.09227 ms 降至 232.60651 ms，差值为 10.48576 ms。

[逐 Tile 记录](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_layer31_conv1_full.csv) · [逐段记录](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_segments.csv) · [读回数据](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_readback.csv) · [周期汇总](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_layer31_conv1_full_cycles.csv)

## 6. 预测与实测对照

预检模型按每个 Tile 的 64 段计算、16 次有效装载和串行写口节拍估算周期。设激活写入量为 X 字节，权重写入量为 W 个 64 位字，计算段数为 N。

```text
N = 4 × 4 × 4 = 64
W = 16 × 576 = 9,216
LOAD = X + W + 2 × N + 1
启动到完成 = LOAD + N + 303 × N + 16 + 80
整层首次启动到最后读回 = 512 × 单 Tile 周期 + 512 × 129 + 511 × 21
```

| 指标 | 1×4 预测 | 1×4 实测 | 2×2 预测 | 2×2 实测 | 两组偏差 |
|---|---:|---:|---:|---:|---:|
| 单 Tile 启动到完成（拍） | 47,329 | 47,329 | 45,281 | 45,281 | 0 |
| 整层启动到完成之和（拍） | 24,232,448 | 24,232,448 | 23,183,872 | 23,183,872 | 0 |
| 整层首次启动到最后读回（拍） | 24,309,227 | 24,309,227 | 23,260,651 | 23,260,651 | 0 |

各次仿真的五个状态周期均与模型逐项一致。以每拍写入 1 字节为基准，整层少写 1,048,576 字节对应 1,048,576 拍。两种计时口径下的额外开销均为 0 拍。

[单 Tile 预检与复核](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g1_layer31_tile/20261229_132039/check_results.txt) · [整层预测与实测复核](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/check_results.txt)

## 7. 适用范围与复核记录

本次结果支持在 `layer3.1.conv1` 固定采用 2×2。节省量来自串行写口的片上激活装载。实验范围限于这一层及其单 Tile 实现，DDR 流量、板级耗时、`conv2`、完整残差块和整网性能需要各自的测量数据。

### 7.1 实验记录

| 阶段 | 验证内容 | 归档依据 |
|---|---|---|
| P8-G1 | 左上角单 Tile，通道 0–7 | [报告](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g1_layer31_tile/20261229_132039/README.md) · [XSim 日志](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g1_layer31_tile/20261229_132039/vivado_xsim.log) |
| P8-G2 | 内部、右侧、底部，首末通道组，共 6 组 | [报告](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g2_layer31_tile/20261229_140038/README.md) · [XSim 日志](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g2_layer31_tile/20261229_140038/vivado_xsim.log) |
| P8-G3 | 单 Tile OOC 资源与时序 | [报告](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g3_layer31_ooc_20261229_191113/README.md) · [对照表](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g3_layer31_ooc_20261229_191113/comparison.csv) |
| P8-G4 | 右下角，首末通道组，共 2 组 | [报告](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g4_layer31_tile/20261229_194405/README.md) · [XSim 日志](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g4_layer31_tile/20261229_194405/vivado_xsim.log) |
| P8-G5 | 整层 512 组对照 | [报告](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/README.md) · [VCS 日志](G5_conv1_full/sim.log) |

单 Tile 运行目录中的 `simulate.log` 为空，归档采用 Vivado 会话日志中包含实际运行、PASS 和结束信息的片段。P8-G5 的服务器预检脚本在解析十六进制向量前将换行符转换为空格，以兼容旧版 Python。最终 VCS 日志和四份 CSV 均通过复核。

### 7.2 复核命令

在 `P8G5` 工作树根目录执行以下命令。P8-G1 预检脚本位于上一级 `p8g_tile` 目录。

```powershell
python -B ../check_p8g1_tile.py --reference reference/p7f_layer3_1 --results reports/p8g1_layer31_tile/20261229_132039
python -B verification/check_p8g2_tile.py --results reports/p8g2_layer31_tile/20261229_140038
python -B verification/check_p8g4_tile.py --results reports/p8g4_layer31_tile/20261229_194405
python -B verification/check_p8g5_layer31_full.py --results reports/p8g5/p8g5-layer31-full.T7MF9r
```

整层复核覆盖 1,024 条 Tile 记录、65,536 条分段记录和 131,072 条物理读回记录。再次运行整层 VCS 仿真时，在已加载 VCS 和 Python 3 的 Linux 环境中执行 `bash verification/run_vcs.sh p8g5-layer31-full`。
