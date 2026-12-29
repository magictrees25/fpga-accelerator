# P8-F 实验进度｜ResNet-18 layer3.1 残差块

更新于 2026 年 12 月 28 日 · 分支 `P8F` · 实验版本 [`11923fc`](https://github.com/magictrees25/fpga-accelerator/commit/11923fcffe06cde648d21b0bf164fc99370a4239)

**本轮已完成。** 两层卷积都采用权重与激活窗口联合复用（C/C）时，完整残差块在 VCS 中用时 **48,618,479 拍**。相对逐位置加载的 A/A，节省 **47,185,920 拍**，周期下降 **49.2524%**，加速 **1.9705×**。全部 50,176 个有效输出与 P7-F 参考逐项一致。

A、B、C 三种 Tile 在 `xc7z020clg484-1` 上均通过 100 MHz 独立综合和布局布线后的内部时序检查。下一步是把 C/C 接入上下游连续仿真，再做 Zynq 板级集成和实测。

## 1. 三组调度与验证范围

实验对象是 `layer3.1` 的两个 3×3 卷积，输入和输出均为 14×14×256，按 HWC 顺序存放。每个 Tile 计算 4×4 个位置、8 个输出通道。每层覆盖 16 个空间起点和 32 个通道组，共 512 个 Tile。两层都使用 8×8 PE 阵列、INT8 输入和权重、INT32 累加及五级 `requant_branch_p8b` 后处理。

| 调度 | 每行四个位置的装载方式 | 每 Tile 权重写入（64 位字） | 每 Tile 激活写入（字节） | 单 Tile `start→done`（拍） |
|---|---|---:|---:|---:|
| A 逐位置 | 每个位置分别装载权重和激活 | 36,864 | 36,864 | 93,409 |
| B 权重复用 | 四个位置共享权重，各自装载激活 | 9,216 | 36,864 | 65,761 |
| C 联合复用 | 在 B 的基础上共享 3×6×64 激活窗口，整层运行时启用尾部屏蔽 | 9,216 | 18,432 | 47,329 |

三组每个 Tile 均完成 64 次装载确认和 18,432 次双元素 FEED。B→C 每个 Tile 少写 18,432 个激活字节，节省 18,432 拍。按一层 512 个 Tile 计算，实测节省 9,437,184 拍。

## 2. 功能仿真进度

| 阶段 | 结果 | 验证内容与记录 |
|---|---|---|
| conv1 左上角单 Tile | PASS | XSim 检查 128 个输出，三组实测周期与模型一致。 |
| conv1 八 Tile | PASS | XSim 覆盖四角和首末通道组，每组 576 个有效输出、448 个尾部读回。 |
| conv1 整层 | PASS | VCS 每组 512 个 Tile，逐项核对各批部分和、最终累加及同步读回。基线为 `a36b414`。 |
| 固定 conv2 为 A | PASS | VCS 对照 A/A、B/A、C/A，三组 conv2 的逐 Tile 周期一致。[周期汇总](p8f_layer31_block/p8f_layer31_block_cycles.csv) |
| conv2 八 Tile | PASS | VCS 共用一次 conv1 C 实际读回，验证恒等捷径和尾部屏蔽。三组各有 184 项输出因捷径改变。[逐 Tile 记录](p8f_layer31_conv2_8tiles/p8f_layer31_conv2_8tiles.csv) |
| 固定 conv1 为 C | PASS | VCS 对照 C/A、C/B、C/C，三组 conv1 的逐 Tile 周期一致。C/A 的 1,024 条记录复现 `51015dc` 基线。[逐 Tile 记录](p8f_layer31_conv2_block/p8f_layer31_conv2_block.csv) |

**整块校验。** 每组独立运行 1,024 个 Tile。conv1 使用零捷径，按 HWC 排列本组实际同步读回的 50,176 个有效值，再交给 conv2。conv2 从原始块输入取恒等捷径，尾部位置的激活和捷径均置零。每层检查 196,608 项中间部分和、65,536 项最终累加值和 65,536 次同步读回，其中 15,360 项为尾部读回。三组最终输出均通过参考比对和组间逐项比对。

在 C/C 中，conv2 的 22,182 项非零捷径改变了 13,728 项最终输出。联合窗口在越界中心屏蔽了 187,040 个非零激活字节。[P7-F 参考向量说明](../reference/p7f_layer3_1/manifest.json)

## 3. 残差块实测周期

组合名称按 `conv1/conv2` 排列。整块周期从 conv1 首次启动到 conv2 末次同步读回，包含两层间的 25 拍交接以及各 Tile 的准备和读回时间。两轮对照都测得相同的 C/A 周期。

| 组合 | 两层 `start→done` 累计（拍） | 整块周期（拍） | 相对 A/A 节省（拍） |
|---|---:|---:|---:|
| A/A | 95,650,816 | 95,804,399 | 0 |
| B/A | 81,495,040 | 81,648,623 | 14,155,776 |
| C/A | 72,057,856 | 72,211,439 | 23,592,960 |
| C/B | 57,902,080 | 58,055,663 | 37,748,736 |
| C/C | 48,464,896 | 48,618,479 | 47,185,920 |

固定 conv1 为 C 后，conv2 从 A 换到 B，整块周期下降 19.6032%。再从 B 换到 C，整块周期下降 16.2554%。从 C/A 到 C/C 合计下降 **32.6721%**，加速 **1.4853×**。[第一轮周期汇总](p8f_layer31_block/p8f_layer31_block_cycles.csv) · [第二轮周期汇总](p8f_layer31_conv2_block/p8f_layer31_conv2_block_cycles.csv)

按 100 MHz 换算，A/A 约为 958.04 ms，C/C 约为 486.18 ms。这是仿真周期的时间估算，板上耗时还需计入实际调度和数据搬运。

## 4. Zynq 资源与时序

Vivado 2023.2 对三个 Tile 分别执行 OOC 综合、布局和布线。器件为 `xc7z020clg484-1`，内部时钟约束为 10 ns。三组均完成布线，路由错误、未约束内部端点、TNS 和 THS 均为 0。

| 布线后指标 | A | B | C | C − B |
|---|---:|---:|---:|---:|
| LUT | 7,992 | 8,580 | 8,567 | −13 |
| FF | 7,307 | 7,344 | 7,324 | −20 |
| DSP | 96 | 96 | 96 | 0 |
| BRAM Tile | 7 | 7 | 7 | 0 |
| 建立裕量 WNS（ns） | +0.170 | +0.760 | +0.191 | −0.569 |
| 保持裕量 WHS（ns） | +0.131 | +0.073 | +0.072 | −0.001 |

C 的激活缓存从 B 的 576 B 增至 1,152 B，BRAM 占用仍为 7 个 Tile。C 的最差建立路径从 K 控制器的清累加信号到 PE 累加寄存器，数据路径延迟 9.787 ns，其中布线占 7.501 ns。板级集成时还需检查实际时钟源、端口位置和 I/O 延迟。[OOC 详细报告](p8f_layer31_ooc_xc7z020_100mhz/README.md) · [资源与时序 CSV](p8f_layer31_ooc_xc7z020_100mhz/comparison.csv)

## 5. 下一步

1. **连续仿真 `layer3.0 → layer3.1 C/C → layer4.0`。** 目前 P8-F 从 `input.mem` 读取块输入，已有下游入口从历史文件读取 `layer3.1` 的输出。下一轮用同一次仿真的实际读回完成两次交接，分别核对 50,176 个 HWC 值，再检查 `layer4.0` 的 25,088 个有效输出。记录两处交接间隔及全链路周期。[上游 P7-M 入口](../tb/tb_fpga_system_top_p7m_layer3_replay.sv) · [下游 P8-C 入口](../tb/tb_fpga_system_top_p8de_p7n_layer4_head.sv)
2. **接入 Zynq PS/PL 调度。** 在板级工程中验证时钟、复位、数据搬运和结果读回，分别记录计算时间与端到端耗时。当前验收范围到残差块仿真和 Tile 级 OOC。

## 6. 实验入口与本地记录

P8F 工作目录为 `D:/resnetcnn/experiments/p8f_tile/P8F`。Linux VCS 使用 L-2016.06_Full64，入口为 [run_vcs.sh](../verification/run_vcs.sh)。在仓库根目录运行相应套件。

```bash
bash verification/run_vcs.sh p8f-layer31-full
bash verification/run_vcs.sh p8f-layer31-block
bash verification/run_vcs.sh p8f-layer31-conv2-8tiles
bash verification/run_vcs.sh p8f-layer31-conv2-block
```

Zynq OOC 通过[独立批处理脚本](../verification/p8f_layer31_ooc.tcl)运行。早期 XSim 工程的器件设置为 `xc7a100tcsg324-1`。以下为早期仿真原始记录的本地位置。

- 单 Tile 结果 `D:/resnetcnn/experiments/p8f_tile/P8F/verification_results/p8f_layer31_tile.sim/p8f_layer31_tile.sim/sim_p8f_layer31_tile/behav/xsim/p8f_layer31_tile_perf.csv`
- conv1 八 Tile 结果 `D:/resnetcnn/experiments/p8f_8tiles/p8f_8tiles.sim/sim_1/behav/xsim/p8f_layer31_conv1_8tiles.csv`
- conv1 整层结果 `D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8F/p8f_layer31_full/p8f_layer31_conv1_full_cycles.csv`
