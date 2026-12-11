# P8-C 实验报告 · layer4.0.conv2 四位置权重复用

2026-12-08 · 核对版本 `p8-timing-opt` / `08e1175` · Vivado 2023.2

**四个输出位置共用一批权重后，`layer4.0.conv2` 全层从首次启动到末次同步读回少用 14,155,776 个周期，降幅 29.59%。** 全部 25,088 个有效 INT8 输出与独立参考一致。优化版通过 Artix-7 上 100 MHz 的 Tile 级布线后时序检查，较 P8-B 多用 458 个 LUT，两版均使用 96 个 DSP 和 7 个 BRAM Tile。

## 实验设计

`conv2` 的输入和输出均为 7×7×512，卷积核 3×3，步长 1，补零 1。一个 Tile 计算 4×4 个空间位置和 8 个输出通道。512 个输入通道分 8 批，每批 64 通道，每个位置和每批对应 `K = 3 × 3 × 64 = 576`。两版都使用 8×8 PE 阵列、P=2 双 K 元素计算核心和 P8-B 流水后处理。

- **P8-B 基线**按位置遍历，一个位置算完 8 批，再移到下一个位置。每次都重新装入激活窗口和权重。性能基线取 `PIPELINED_POST=1` 的完整残差块仿真中 `mode=2` 的 256 行。布局布线对照顶层将 `cfg_mode` 固定为 `2'd2`。 [P8-B 逐 Tile 记录](../reports/P8AB_layer4_full_20261207_152933_27396/tiles_b.csv) · [P8-B 对照顶层](../verification/p8b_layer4_0_conv2_ooc_top.sv)
- **P8-C `reuse4`** 将 Tile 的每一行作为一组。对同一批输入通道，先装一次权重，依次计算该行四个位置。每个位置独立保存 8 路 INT32 部分和，第一批覆盖旧值，后续批次只累加到对应位置。四个位置都完成第八批后，才逐位置送入 P8-B 后处理，完成重定标、有符号捷径相加、ReLU 和输出写回。每个位置仍按原方式装入激活窗口，越界采样补零。 [P8-C RTL](../rtl/fpga_system_top_p8c_layer4_0_conv2_reuse4.sv) · [流水后处理](../rtl/requant_branch_p8b.sv)

## 功能验证

XSim 使用 P7-G 独立整数参考。TB 从参考数据取 `conv1` 输出和有符号投影捷径，在累加前检查所选位置的历史部分和，写回后逐通道与该位置的参考值比对，以检测位置间串累加。前七批检查 INT32 部分和，第八批检查最终累加值，随后核对后处理写回和同步读回。全层只复位一次，每个 Tile 设 250,000 周期超时。 [参考数据清单](../reference/p7g_layer4_0/manifest.json) · [整层 Testbench](../tb/tb_fpga_system_top_p8c_layer4_0_conv2_reuse4_full.sv)

| 仿真范围 | 中间 INT32 部分和 | 最终 INT32 累加值 | 有效 INT8 输出 | 边界尾位读回 | 同步读回总数 | 结果 |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| 单 Tile，左上角，输出通道 0～7 | 896 | 128 | 128 | 0 | 128 | PASS |
| 8 个 Tile，四个空间起点 × 首尾两组输出通道 | 7,168 | 1,024 | 784 | 240 | 1,024 | PASS |
| 整层 256 个 Tile，四个空间起点 × 64 组输出通道 | 229,376 | 32,768 | 25,088 | 7,680 | 32,768 | PASS |

完整回归中，7×7×512 个有效输出各读回一次。右侧和底部 Tile 超出 7×7 范围的输出槽位按 `tail.mem` 的逐通道参考值校验，单独计入 7,680 次尾位读回。 [单 Tile 日志](../fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8c_reuse4/behav/xsim/simulate.log) · [8 Tile 日志](../fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8c_8tiles/behav/xsim/simulate.log) · [整层日志](../fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8c_full/behav/xsim/simulate.log)

## 权重写入与周期

| 单个 Tile 的活动 | P8-B | P8-C `reuse4` |
| --- | ---: | ---: |
| 权重装载批次 | 128 | 32 |
| 64 位权重 BRAM 写入 | 73,728 | 18,432 |
| 8 位激活 BRAM 写入 | 73,728 | 73,728 |
| 双 K 元素 FEED | 36,864 | 36,864 |

P8-B 的权重写入次数由其装载循环得出（16 个位置 × 8 批 × 576 字）。P8-C 的 Testbench 统计实际 BRAM 写使能和 FEED，测得 4 组 × 8 批 × 576 字，权重写入减少 **75%**。左上角 Tile 的激活写入含 11,776 个补零字节。在此次串行装载、每拍写一个权重字的条件下，少写 55,296 个权重字，对应实测少用 55,296 个周期。 [基线装载循环](../tb/tb_fpga_system_top_p7g_layer4_0_block.sv) · [单 Tile 计数与检查](../tb/tb_fpga_system_top_p8c_layer4_0_conv2_reuse4.sv)

整层共测得 8,192 次权重装载、4,718,592 次 64 位权重写入、18,874,368 次 8 位激活写入和 9,437,184 次双 K 元素 FEED。 [整层流量统计](../fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8c_full/behav/xsim/simulate.log)

| 周期统计范围 | P8-B（拍） | P8-C（拍） | 节省（拍） | 降幅 |
| --- | ---: | ---: | ---: | ---: |
| 单 Tile，`start → done` | 186,721 | 131,425 | 55,296 | 29.61% |
| 8 个 Tile，逐 Tile 周期之和 | 1,493,768 | 1,051,400 | 442,368 | 29.61% |
| 整层 256 个 Tile，逐 Tile 周期之和 | 47,800,576 | 33,644,800 | 14,155,776 | 29.61% |
| 整层首次 `start` 至末次同步读回 | 47,838,699 | 33,682,923 | 14,155,776 | 29.59% |

`start → done` 从接受启动的时钟沿计到最后一笔后处理结果写回，包含运行中的激活和权重装载。整层首启至末读回还包含输出读回和相邻 Tile 之间的准备，两版这部分均为 38,123 拍。按 100 MHz 折算，整层节省约 **141.558 ms**。 [8 Tile 逐项记录](../fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8c_8tiles/behav/xsim/reuse4_8tiles.csv) · [256 Tile 逐项记录](../fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8c_full/behav/xsim/reuse4_full.csv)

## 100 MHz 布线后时序与资源

两版在 `xc7a100tcsg324-1` 上使用相同的 10.000 ns `sys_clk` 约束，依次执行 OOC 综合、优化、布局和布线。下表取两版完成布线后的结果，差值按 P8-C 减 P8-B 计算。 [时钟约束](../fpga_ai_accelerator/fpga_ai_accelerator.srcs/constrs_1/new/fpga_system_top.xdc) · [本次实现对照 CSV](../reports/P8BC_conv2_ooc_20261208_142552_15216/comparison.csv)

| 布线后指标 | P8-B `conv2` | P8-C `reuse4` | 差值 |
| --- | ---: | ---: | ---: |
| 最差建立裕量 WNS（ns） | +0.259 | +0.158 | −0.101 |
| 总建立负裕量 TNS（ns） | 0.000 | 0.000 | 0.000 |
| 最差保持裕量 WHS（ns） | +0.070 | +0.133 | +0.063 |
| 总保持负裕量 THS（ns） | 0.000 | 0.000 | 0.000 |
| LUT | 7,991 | 8,449 | +458 |
| FF | 7,303 | 7,095 | −208 |
| DSP | 96 | 96 | 0 |
| BRAM Tile | 7 | 7 | 0 |

P8-C 最差建立路径从后处理第 0 路的 `valid_pipe_reg[0]` 到第 1 路的 `product_skip_q_reg[2]` 时钟使能端。该路径的数据延迟为 9.553 ns，其中布线占 9.097 ns（95.2%）。 [P8-C 建立路径报告](../reports/P8BC_conv2_ooc_20261208_142552_15216/reuse4/setup_paths.rpt) · [保持路径报告](../reports/P8BC_conv2_ooc_20261208_142552_15216/reuse4/hold_paths.rpt)

## 在 Vivado Tcl Console 复跑

**整层功能与周期。** Design Top 为 `fpga_system_top_p8c_layer4_0_conv2_reuse4`，Simulation Top 为 `tb_fpga_system_top_p8c_layer4_0_conv2_reuse4_full`。设置脚本选择 `sim_p8c_full` 并指定参考数据和 P8-B 周期 CSV。

```tcl
set p8c_repo {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
source [file join $p8c_repo verification setup_p8c_layer4_0_conv2_full.tcl]
launch_simulation -simset sim_p8c_full -mode behavioral
run all
```

**OOC 时序与资源。** 在 Tcl Console 执行以下命令启动后台对照。随后可重复执行最后一行查看进度，完成后会显示 `comparison.csv`。

```tcl
source {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/verification/p8bc_layer4_0_conv2_ooc.tcl}
set ooc_dir [p8bc_ooc::start]
p8bc_ooc::status $ooc_dir
```

## 下一步

将 `reuse4` 接入 `layer4.0` 残差块，用 `conv1` 和投影捷径的实际 RTL 读回数据驱动 `conv2`。逐项核对 25,088 个整块输出，再按整块首次启动至末次读回的口径，与 P8-B 的 74,768,875 拍实测基线对照。 [P8-B 整块周期汇总](../reports/P8AB_layer4_full_20261207_152933_27396/cycle_summary.csv)
