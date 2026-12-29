# P8-G6b 同一 RTL 下的 1×4 与 2×2 公平 OOC 对照

**两组均满足 100 MHz 单 Tile 内部时序约束。** 2×2 的最差建立裕量为 +0.397 ns，最差保持裕量为 +0.132 ns。相较 1×4，本次实现少用 6 个 LUT，FF、DSP 和 BRAM 用量相同。

## 对照条件

2026-12-29，Vivado 2023.2，SW Build 4029153，器件 `xc7z020clg484-1`，`general.maxThreads=2`。顶层为 `fpga_system_top_p8g6_layer31_shape_tile`。两次独立执行综合、优化、布局和布线，时钟 `sys_clk` 周期为 10.000 ns。

两组的 11 个 RTL 文件和 1 份 XDC 的 SHA-256 逐项一致，也与当前 P8G6 工作树的文件匹配。综合后端口表逐行一致，包含 921 个输入位和 46 个输出位。模式、位置掩码、捷径写入、偏置和乘数端口均保留。

`build.txt` 及 Vivado 批处理日志确认两组都启用了 `ACT_REUSE=1` 和 `MASK_TAIL_CENTERS=1`，仅切换 `SQUARE`。实际综合参数绑定如下。

| 参数 | A · 1×4 | B · 2×2 |
|---|---:|---:|
| SQUARE | 0 | 1 |
| 激活窗口大小 MAX_BYTES | 1,152 | 1,024 |

两组均通过 G6a 右下角单 Tile 的功能回归，128 个物理读回值逐项相等，并匹配 P7-F 参考数据。 [G6a 功能报告](../p8g6_layer31_tile/20261229_231352/README.md)

## 布线后资源

| 指标 | 1×4 | 2×2 | 2×2 减 1×4 |
|---|---:|---:|---:|
| LUT | 8,471 | 8,465 | −6（−0.071%） |
| 逻辑 LUT | 8,043 | 8,037 | −6 |
| 存储 LUT | 428 | 428 | 0 |
| FF | 7,110 | 7,110 | 0 |
| DSP | 96 | 96 | 0 |
| BRAM Tile | 7 | 7 | 0 |
| RAMB36E1 | 6 | 6 | 0 |
| RAMB18E1 | 2 | 2 | 0 |

分层报告显示，2×2 的激活存储模块 `u_activation` 少用 2 个 LUT，K 控制器 `u_kctrl` 少用 4 个 LUT。顶层局部逻辑多用 1 个 LUT。整体用量以布线后资源总表为准。

## 100 MHz 时序

| 检查项 | 1×4 | 2×2 | 2×2 减 1×4 |
|---|---:|---:|---:|
| 最差建立裕量 WNS（ns） | +0.330 | +0.397 | +0.067 |
| 总负建立裕量 TNS（ns） | 0.000 | 0.000 | 0.000 |
| 最差保持裕量 WHS（ns） | +0.132 | +0.132 | 0.000 |
| 总负保持裕量 THS（ns） | 0.000 | 0.000 | 0.000 |
| 最差脉宽裕量 WPWS（ns） | +3.750 | +3.750 | 0.000 |
| 总负脉宽裕量 TPWS（ns） | 0.000 | 0.000 | 0.000 |
| 建立 / 保持 / 脉宽失败端点 | 0 / 0 / 0 | 0 / 0 / 0 | 0 / 0 / 0 |
| 未约束内部端点 | 0 | 0 | 0 |
| 已布线 / 可布线网络 | 14,476 / 14,476 | 14,473 / 14,473 | −3 / −3 |
| 布线错误 | 0 | 0 | 0 |

两组最差建立路径均来自后处理的 `gen_lane[7].u_post/valid_pipe_reg[0]`，终点为乘积寄存器的时钟使能端。该使能网络的扇出均为 777。

| 最差建立路径 | 1×4 | 2×2 |
|---|---|---|
| 终点 | `gen_lane[7].u_post/product_skip_q_reg[1]/CE` | `gen_lane[6].u_post/product_skip_q_reg[15]/CE` |
| 数据路径延迟 | 9.381 ns | 9.350 ns |
| 逻辑延迟 | 0.518 ns | 0.518 ns |
| 布线延迟及占比 | 8.863 ns（94.478%） | 8.832 ns（94.460%） |

## 结果解释与适用范围

G3 的原 1×4 顶层还保留投影模式和动态控制。G6b 将两种窗口放在同一份单模式 RTL 中比较，资源差异由 G3 的 102 个 LUT、214 个 FF 缩小为 6 个 LUT、0 个 FF。G6b 的 +0.067 ns 建立裕量差反映本次布局布线结果。一次实现不足以判断最高频率的稳定差异。

本次 PASS 覆盖单 Tile 的内部时序。两组均有 908 个输入端口和 46 个输出端口未设置 I/O 延迟，时钟端口未设置 `HD.CLK_SRC`。两组 DRC 各报告 364 条警告，包含 DSP 流水线、BRAM 异步控制及 PS7 等检查，批处理日志没有错误或严重警告。顶层集成时需按实际时钟与接口约束重新检查。

## 原始证据

| 文件 | 1×4 | 2×2 |
|---|---|---|
| 构建和接口 | [构建信息](reuse_1x4/build.txt) · [哈希](reuse_1x4/SHA256SUMS) · [端口](reuse_1x4/ports.csv) | [构建信息](reuse_2x2/build.txt) · [哈希](reuse_2x2/SHA256SUMS) · [端口](reuse_2x2/ports.csv) |
| 资源 | [综合](reuse_1x4/synth_utilization.rpt) · [布线](reuse_1x4/routed_utilization.rpt) · [分层](reuse_1x4/routed_hierarchy.rpt) | [综合](reuse_2x2/synth_utilization.rpt) · [布线](reuse_2x2/routed_utilization.rpt) · [分层](reuse_2x2/routed_hierarchy.rpt) |
| 时序 | [时钟](reuse_1x4/clocks.rpt) · [汇总](reuse_1x4/routed_timing.rpt) · [建立](reuse_1x4/setup_paths.rpt) · [保持](reuse_1x4/hold_paths.rpt) | [时钟](reuse_2x2/clocks.rpt) · [汇总](reuse_2x2/routed_timing.rpt) · [建立](reuse_2x2/setup_paths.rpt) · [保持](reuse_2x2/hold_paths.rpt) |
| 布线与检查 | [布线状态](reuse_1x4/route_status.rpt) · [DRC](reuse_1x4/routed_drc.rpt) · [DCP](reuse_1x4/routed.dcp) | [布线状态](reuse_2x2/route_status.rpt) · [DRC](reuse_2x2/routed_drc.rpt) · [DCP](reuse_2x2/routed.dcp) |

[对照表](comparison.csv) · [执行进度](progress.log) · [批处理日志](../../verification_results/g6_ooc_batch_20261229_233551_183/vivado.log) · [Python 复核输出](check_results.txt) · [G3 历史结果](../p8g3_layer31_ooc_20261229_191113/comparison.csv)

在 P8G6 根目录复核对照表的 11 项指标及差值。

```powershell
python -B ../check_p8g_followup.py --repo . --ooc "reports/p8g6_layer31_ooc_20261229_233551_183/comparison.csv"
```
