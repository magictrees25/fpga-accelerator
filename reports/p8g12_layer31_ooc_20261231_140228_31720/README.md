# P8-G12｜layer3.1.conv1 的 B/C/D/E 公平 OOC 实测

**2026 年 12 月 31 日 · Vivado 2023.2 · 单 Tile · 100 MHz**

## 1. 结论

**B、C、D、E 四组均完成布线并通过 100 MHz 内部时序检查。** 全流程跳过空组的 E 相对 B 增加 88 个 LUT（1.0368%）和 1 个 FF（0.0140%），最差建立裕量为 +0.434 ns，最差保持裕量为 +0.144 ns。四组都使用 96 个 DSP 和 7 个 BRAM Tile。

D 的建立裕量最大，为 +0.685 ns。B 的裕量最小，仍有 +0.136 ns。四组的最差建立路径均位于后处理模块 `u_post`。B、C 的主要延迟来自高扇出使能网络，D、E 的主要延迟来自乘法结果的 DSP 级联和进位链。

本次结果对应单 Tile 的内部时序。整层行为仿真中，E 比 B 从首次启动到最后一次读地址采样节省 5,448,960 拍，降幅 23.425656%。该周期收益来自 G11，资源与时序来自本次 G12 布线结果。[G11 实测报告](../P8G11_layer3.1.conv1_整层连续验证实验报告.md)

## 2. 公平性与实现条件

使用 `P8G12` 工作树，基线为 `P8G11` 提交 `cda49d1`。四组直接综合同一份 [G9 顶层](../../rtl/fpga_system_top_p8g9_layer31_shape_tile.sv)，每组独立执行 OOC 综合、优化、布局和布线。实现使用 Vivado 2023.2 SW Build 4029153、器件 `xc7z020clg484-1` 和 2 个线程。沿用 [G6b 的 XDC](../../fpga_ai_accelerator/fpga_ai_accelerator.srcs/constrs_1/new/fpga_system_top.xdc)，唯一时钟 `sys_clk` 的周期为 10.000 ns。

| 组别 | SKIP_EMPTY_GROUP | SKIP_EMPTY_COMPUTE | SKIP_EMPTY_OUTPUT | 空组处理 |
|---|---:|---:|---:|---|
| B | 0 | 0 | 0 | 全部装载、计算和输出 |
| C | 1 | 0 | 0 | 跳过载荷写入，保留计算与输出 |
| D | 1 | 1 | 0 | 跳过装载和计算，保留送零后处理及输出 |
| E | 1 | 1 | 1 | 跳过空组全部工作 |

四组均为 `ACT_REUSE=1`、`MASK_TAIL_CENTERS=1`、`SQUARE=1`。综合日志确认四组的激活窗口 `MAX_BYTES` 均为 1,024 字节。11 个 RTL 文件和 1 份 XDC 的 SHA-256 在四组间完全一致，并与工作树逐项匹配。10 个公共 RTL 文件和 XDC 与 G6b 归档一致。四组综合后端口表均含 921 个输入位、46 个输出位，逐字节匹配 G6b 的 2×2 接口。[G6b 归档](../p8g6_layer31_ooc_20261229_233551_183/README.md)

## 3. 布线后资源增量

表中的差值均为后组减前组。总量取自布线后资源报告，并与分层报告的顶层总计核对。

| 指标 | B | C | D | E | C−B | D−C | E−D | D−B | E−B |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| LUT 总量 | 8488 | 8561 | 8579 | 8576 | +73 | +18 | -3 | +91 | +88 |
| 逻辑 LUT | 8060 | 8133 | 8151 | 8148 | +73 | +18 | -3 | +91 | +88 |
| 存储 LUT | 428 | 428 | 428 | 428 | 0 | 0 | 0 | 0 | 0 |
| FF | 7126 | 7128 | 7134 | 7127 | +2 | +6 | -7 | +8 | +1 |
| DSP | 96 | 96 | 96 | 96 | 0 | 0 | 0 | 0 | 0 |
| BRAM Tile | 7 | 7 | 7 | 7 | 0 | 0 | 0 | 0 | 0 |
| RAMB36E1 | 6 | 6 | 6 | 6 | 0 | 0 | 0 | 0 | 0 |
| RAMB18E1 | 2 | 2 | 2 | 2 | 0 | 0 | 0 | 0 | 0 |

B→C 增加 73 个 LUT，分层报告中 `u_weight` 从 76 增至 145 个 LUT，增量为 69 个。D→E 减少 3 个 LUT 和 7 个 FF。四组存储 LUT 都是 428 个，因此总 LUT 的变化全部来自逻辑 LUT。以上增量对应本次布线后的整体实现，分层归属以各组报告为准。

## 4. 100 MHz 内部时序

| 指标 | B | C | D | E |
|---|---:|---:|---:|---:|
| WNS（ns） | +0.136 | +0.266 | +0.685 | +0.434 |
| TNS（ns） | 0.000 | 0.000 | 0.000 | 0.000 |
| WHS（ns） | +0.094 | +0.127 | +0.095 | +0.144 |
| THS（ns） | 0.000 | 0.000 | 0.000 | 0.000 |
| WPWS（ns） | +3.750 | +3.750 | +3.750 | +3.750 |
| TPWS（ns） | 0.000 | 0.000 | 0.000 | 0.000 |
| 建立失败端点 | 0 | 0 | 0 | 0 |
| 保持失败端点 | 0 | 0 | 0 | 0 |
| 脉宽失败端点 | 0 | 0 | 0 | 0 |
| 无时钟端点 | 0 | 0 | 0 | 0 |
| 未约束内部端点 | 0 | 0 | 0 | 0 |
| 已布线网络 | 14498 | 14508 | 14534 | 14537 |
| 布线错误 | 0 | 0 | 0 | 0 |

四组的可布线网络数分别为 14,498、14,508、14,534、14,537，均与已布线网络数相等。建立、保持和脉宽检查均有受约束端点，失败端点均为零。四组的时序汇总均显示用户指定的时序约束已满足。

每组 DRC 有 364 条警告，涉及 DSP 流水线、BRAM 异步控制、无可布线负载和 PS7 等规则。批处理日志中没有错误或严重警告。每组有 920 个输入和 46 个输出端口未设置 I/O 延迟，100 MHz 结论限于 OOC 单 Tile 内部路径。

## 5. 关键路径

### 最差建立路径

以下为每组布线后建立路径报告的首条路径，延迟单位为 ns。

| 组别 | 起点 | 终点 | 数据延迟 | 逻辑 | 布线 | 布线占比 | 逻辑级数 |
|---|---|---|---:|---:|---:|---:|---:|
| B | `gen_lane[7].u_post/valid_pipe_reg[1]/C` | `gen_lane[6].u_post/rounded_skip_q_reg[21]/CE` | 9.575 | 0.456 | 9.119 | 95.238% | 0 |
| C | `gen_lane[7].u_post/valid_pipe_reg[1]/C` | `gen_lane[5].u_post/rounded_q_reg[36]/CE` | 9.445 | 0.456 | 8.989 | 95.172% | 0 |
| D | `gen_lane[4].u_post/product_q0__1/CLK` | `gen_lane[4].u_post/product_q_reg[64]/D` | 9.340 | 7.887 | 1.453 | 15.559% | 15 |
| E | `gen_lane[3].u_post/product_q0__1/CLK` | `gen_lane[3].u_post/product_q_reg[64]/D` | 9.544 | 7.495 | 2.049 | 21.466% | 13 |

B、C 的起点相同，均为第 7 路后处理的 `valid_pipe_reg[1]`，终点为舍入级寄存器的使能端。该使能网络扇出为 593，布线占数据路径延迟的约 95%。C 的布线延迟比 B 少 0.130 ns，建立裕量增加 0.130 ns。

D、E 的路径从 DSP48E1 乘积级联出发，经 LUT2 和 CARRY4 到达 `product_q_reg[64]`。E 相对 D 的逻辑延迟减少 0.392 ns，布线延迟增加 0.596 ns，数据路径合计增加 0.204 ns。实际建立裕量减少 0.251 ns，包含时钟路径等时序因素。一次布局布线的裕量差仅描述本轮实现。

### 最差保持路径

| 组别 | 起点 | 终点 | WHS（ns） |
|---|---|---|---:|
| B | `gen_lane[4].u_post/out_data_reg[6]/C` | `u_output/mem_reg_1/DIBDI[30]` | +0.094 |
| C | `seq_idx_reg[1]_rep__1/C` | `partial_sum_reg_0_3_158_158/SP/ADR1` | +0.127 |
| D | `gen_lane[4].u_post/out_data_reg[3]/C` | `u_output/mem_reg_1/DIBDI[27]` | +0.095 |
| E | `u_array/gen_row[2].gen_col[6].u_pe/act_reg_reg[0]/C` | `u_array/gen_row[2].gen_col[7].u_pe/act_reg_reg[0]/D` | +0.144 |

B、D 的最差保持路径从后处理输出寄存器到输出 BRAM。C 对应部分和地址控制，E 对应相邻 PE 间的激活传递。四组的保持裕量均为正。

## 6. 证据与复现

[对照表](comparison.csv) · [进度记录](progress.log) · [独立复核记录](check_results.txt) · [Vivado 日志](../../verification_results/g12_ooc_batch_20261231_140228_31720/vivado.log) · [控制台日志](../../verification_results/g12_ooc_batch_20261231_140228_31720/console.log) · [命令记录](../../verification_results/g12_ooc_batch_20261231_140228_31720/vivado.jou)

| 组别 | 实现与输入 | 资源 | 时序 | 布线与检查 | 检查点 |
|---|---|---|---|---|---|---|
| B | [构建](B/build.txt) · [哈希](B/SHA256SUMS) · [端口](B/ports.csv) | [总量](B/routed_utilization.rpt) · [分层](B/routed_hierarchy.rpt) | [汇总](B/routed_timing.rpt) · [建立](B/setup_paths.rpt) · [保持](B/hold_paths.rpt) | [状态](B/route_status.rpt) · [DRC](B/routed_drc.rpt) | [DCP](B/routed.dcp) |
| C | [构建](C/build.txt) · [哈希](C/SHA256SUMS) · [端口](C/ports.csv) | [总量](C/routed_utilization.rpt) · [分层](C/routed_hierarchy.rpt) | [汇总](C/routed_timing.rpt) · [建立](C/setup_paths.rpt) · [保持](C/hold_paths.rpt) | [状态](C/route_status.rpt) · [DRC](C/routed_drc.rpt) | [DCP](C/routed.dcp) |
| D | [构建](D/build.txt) · [哈希](D/SHA256SUMS) · [端口](D/ports.csv) | [总量](D/routed_utilization.rpt) · [分层](D/routed_hierarchy.rpt) | [汇总](D/routed_timing.rpt) · [建立](D/setup_paths.rpt) · [保持](D/hold_paths.rpt) | [状态](D/route_status.rpt) · [DRC](D/routed_drc.rpt) | [DCP](D/routed.dcp) |
| E | [构建](E/build.txt) · [哈希](E/SHA256SUMS) · [端口](E/ports.csv) | [总量](E/routed_utilization.rpt) · [分层](E/routed_hierarchy.rpt) | [汇总](E/routed_timing.rpt) · [建立](E/setup_paths.rpt) · [保持](E/hold_paths.rpt) | [状态](E/route_status.rpt) · [DRC](E/routed_drc.rpt) | [DCP](E/routed.dcp) |

独立复核从四组原始报告重算 `comparison.csv` 的 31 行指标和全部差值，并交叉核对时序汇总与每组前 10 条建立和保持路径。结果一致。

在 Vivado 2023.2 Tcl Console 中运行 [G12 入口](../../verification/p8g12_layer31_ooc.tcl)。每次启动建立独立的批处理及结果目录。

```tcl
source D:/resnetcnn/experiments/p8g_tile/P8G12/verification/p8g12_layer31_ooc.tcl
set g12 [::p8g12_ooc::start]
::p8g12_ooc::status $g12
```
