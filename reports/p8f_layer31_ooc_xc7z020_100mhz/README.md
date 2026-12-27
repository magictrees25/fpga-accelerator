# P8-F layer3.1 三组 Tile 的 Zynq OOC 资源与时序对照

Vivado 2023.2 在 `xc7z020clg484-1` 上完成了 A、B、C 三组独立综合、布局和布线。三组均满足 **100 MHz（10 ns）内部时序约束**，布线错误和未约束内部端点均为 0。

## 布线后结果

| 指标 | A 逐位置 | B 四位置权重复用 | C 权重与激活联合复用 | B − A | C − B | C − A |
|---|---:|---:|---:|---:|---:|---:|
| LUT | 7,992 | 8,580 | 8,567 | +588 | −13 | +575 |
| FF | 7,307 | 7,344 | 7,324 | +37 | −20 | +17 |
| DSP | 96 | 96 | 96 | 0 | 0 | 0 |
| BRAM Tile | 7 | 7 | 7 | 0 | 0 | 0 |
| WNS（ns） | +0.170 | +0.760 | +0.191 | +0.590 | −0.569 | +0.021 |
| TNS（ns） | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |
| WHS（ns） | +0.131 | +0.073 | +0.072 | −0.058 | −0.001 | −0.059 |
| THS（ns） | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 | 0.000 |

[资源和时序对照 CSV](comparison.csv)

B→C 将激活缓存从 576 B 扩至 1,152 B，并启用尾部屏蔽。两组均使用 6 个 RAMB36E1 和 2 个 RAMB18E1，合计 7 个 BRAM Tile。C 的建立裕量比 B 少 0.569 ns。B 的最差建立路径在后处理乘法器，C 的最差建立路径在清累加控制到 PE 累加寄存器之间。

## 最差路径与布线情况

| 组别 | 最差建立路径 | 数据路径延迟（ns） | 最差保持路径 | 完成布线的网络数 |
|---|---|---:|---|---:|
| A | `u_kctrl/clear_acc_saved_reg` → `u_array/gen_row[1].gen_col[5].u_pe/acc_reg_reg[29]` | 9.855 | `gen_post[7].u_post/out_data_reg[20]` → `u_output/mem_reg_3/DIADI[28]` | 14,085 |
| B | `gen_lane[0].u_post/product_q0__1` → `gen_lane[0].u_post/product_q_reg[64]` | 9.218 | `gen_lane[6].u_post/out_data_reg[8]` → `u_output/mem_reg_2/DIBDI[24]` | 14,770 |
| C | `u_kctrl/clear_acc_saved_reg` → `u_array/gen_row[7].gen_col[0].u_pe/acc_reg_reg[29]` | 9.787 | `gen_lane[4].u_post/out_data_reg[7]` → `u_output/mem_reg_1/DIBDI[31]` | 14,739 |

C 的最差建立路径中，布线延迟为 7.501 ns，占数据路径延迟的 76.64%。三组的建立、保持和脉宽检查均为 0 个失败端点。

| 组别 | 原始报告 |
|---|---|
| A | [布线状态](A/route_status.rpt) · [资源](A/routed_utilization.rpt) · [时序](A/routed_timing.rpt) · [建立路径](A/setup_paths.rpt) · [保持路径](A/hold_paths.rpt) |
| B | [布线状态](B/route_status.rpt) · [资源](B/routed_utilization.rpt) · [时序](B/routed_timing.rpt) · [建立路径](B/setup_paths.rpt) · [保持路径](B/hold_paths.rpt) |
| C | [布线状态](C/route_status.rpt) · [资源](C/routed_utilization.rpt) · [时序](C/routed_timing.rpt) · [建立路径](C/setup_paths.rpt) · [保持路径](C/hold_paths.rpt) |

## 实验条件

P8F 基线为 `51015dc`。A 使用 `fpga_system_top_p8f_layer3_1_position_tile`。B 和 C 使用 `fpga_system_top_p8f_layer3_1_reuse4_tile`，参数 `ACT_REUSE` 和 `MASK_TAIL_CENTERS` 在 B 中均为 0，在 C 中均为 1。三组保留运行时 `cfg_mode` 和捷径输入。

三组沿用同一份 10 ns 内部时钟约束，依次执行 `synth_design -mode out_of_context`、`opt_design`、`place_design` 和 `route_design`。本次 OOC 只约束 Tile 内部时钟。Vivado 提示缺少上游时钟源位置和端口位置约束，输入输出延迟需在板级集成时检查。

[批处理 Tcl](../../verification/p8f_layer31_ooc.tcl) · [时钟约束](../../fpga_ai_accelerator/fpga_ai_accelerator.srcs/constrs_1/new/fpga_system_top.xdc)

在新的工作目录运行以下命令，报告目录使用一个尚未创建的路径。

```powershell
$repo = 'D:/resnetcnn/experiments/p8f_tile/P8F'
$report = Join-Path $repo 'reports/p8f_layer31_ooc_xc7z020_100mhz_rerun'
& 'D:/Xilinx/Vivado/2023.2/bin/vivado.bat' -mode batch -notrace -source "$repo/verification/p8f_layer31_ooc.tcl" -tclargs $report
```
