# P8-G3 单 Tile OOC 资源与时序对照

**2×2 在本次布线后满足 100 MHz 内部时钟约束。** 相比 1×4，建立裕量增加 0.206 ns，保持裕量增加 0.060 ns，少用 102 个 LUT 和 214 个 FF。两组均使用 96 个 DSP 和 7 个 BRAM Tile。

## 实验条件

2026-12-29，Vivado 2023.2，Build 4029153，器件 `xc7z020clg484-1`。两组分别对 `layer3.1.conv1` 单 Tile 进行 OOC 综合、优化、布局和布线。1×4 使用 P8-F 的 `fpga_system_top_p8f_layer3_1_reuse4_tile`，2×2 使用 P8-G1 的 `fpga_system_top_p8g1_layer3_1_reuse2x2_tile`。两组均设 `ACT_REUSE=1` 和 `MASK_TAIL_CENTERS=1`，保留运行时模式、有效位置掩码和捷径输入。沿用 P8-F 的 `sys_clk` 约束，周期 10.000 ns。

## 布线后结果

| 指标 | 1×4 | 2×2 | 2×2 减 1×4 |
|---|---:|---:|---:|
| LUT | 8,567 | 8,465 | −102（−1.19%） |
| FF | 7,324 | 7,110 | −214（−2.92%） |
| DSP | 96 | 96 | 0 |
| BRAM Tile | 7 | 7 | 0 |
| WNS（ns） | +0.191 | +0.397 | +0.206 |
| TNS（ns） | 0.000 | 0.000 | 0.000 |
| WHS（ns） | +0.072 | +0.132 | +0.060 |
| THS（ns） | 0.000 | 0.000 | 0.000 |
| 最差脉宽裕量 WPWS（ns） | +3.750 | +3.750 | 0.000 |
| 未约束内部端点 | 0 | 0 | 0 |
| 布线错误 | 0 | 0 | 0 |

两组的建立、保持和脉宽检查均有 0 个失败端点。1×4 的 14,739 条可布线网络和 2×2 的 14,473 条可布线网络全部完成布线。两组均使用 6 个 RAMB36E1 和 2 个 RAMB18E1。2×2 的 LUT 减少量全部来自逻辑 LUT，存储 LUT 均为 428 个。原始报告与 [comparison.csv](comparison.csv) 的 11 行结果及差值一致。

## 最差建立路径

- **1×4** 从 K 控制器清累加信号 `u_kctrl/clear_acc_saved_reg` 到 PE 累加寄存器 `u_array/gen_row[7].gen_col[0].u_pe/acc_reg_reg[29]`，数据路径延迟 9.787 ns，布线占 7.501 ns。
- **2×2** 从后处理 `gen_lane[7].u_post/valid_pipe_reg[0]` 到 `gen_lane[6].u_post/product_skip_q_reg[15]` 的时钟使能端。数据路径延迟 9.350 ns，其中布线占 8.832 ns（94.46%）。该使能网络扇出为 777。

## 适用范围

本次结论限于单 Tile 的内部时钟。两组报告均显示 908 个输入端口和 46 个输出端口未设置 I/O 延迟，OOC 时钟端口缺少 `HD.CLK_SRC`。实际集成时需按顶层时钟源与接口约束重新检查时序。

| 原始报告 | 1×4 | 2×2 |
|---|---|---|
| 时钟及布线 | [时钟](reuse_1x4/clocks.rpt) · [布线](reuse_1x4/route_status.rpt) | [时钟](reuse_2x2/clocks.rpt) · [布线](reuse_2x2/route_status.rpt) |
| 资源及时序 | [资源](reuse_1x4/routed_utilization.rpt) · [时序](reuse_1x4/routed_timing.rpt) | [资源](reuse_2x2/routed_utilization.rpt) · [时序](reuse_2x2/routed_timing.rpt) |
| 路径 | [建立](reuse_1x4/setup_paths.rpt) · [保持](reuse_1x4/hold_paths.rpt) | [建立](reuse_2x2/setup_paths.rpt) · [保持](reuse_2x2/hold_paths.rpt) |

[运行进度](progress.log) · [批处理 Tcl](../../verification/p8g3_layer31_ooc.tcl) · [时钟约束](../../fpga_ai_accelerator/fpga_ai_accelerator.srcs/constrs_1/new/fpga_system_top.xdc)
