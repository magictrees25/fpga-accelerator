# ResNet-18 FPGA 加速器｜工程、Git 分支与实验报告索引

**核对日期 2026-12-30（本机时间）**　[GitHub 仓库](https://github.com/magictrees25/fpga-accelerator) · [远端分支](https://github.com/magictrees25/fpga-accelerator/branches/all) · [本地实验总目录](D:/resnetcnn/experiments) · [上板产物](D:/resnetcnn/output) · [experiment-archive](https://github.com/magictrees25/fpga-accelerator/tree/experiment-archive)

**找代码看分支和提交，找结果看报告与原始数据。** 原始仓库的主工作目录现在检出 `P9A`。P8-D 的报告仍在这里，复现 P8-D 应取 [p8-timing-opt 固定版本](https://github.com/magictrees25/fpga-accelerator/tree/9b7d855b33417a0c176d24fa90c7f628eddb218e)。论文优化线最新已核实到 **P8-G9**，在 `P8G7` 目录。实板线最新核到 **P9D**，在 C 盘工作树，板上输出在 D 盘。

## 1. 写论文时先打开这些文件

**实验归档**　[本地 README](D:/resnetcnn/experiment-archive/README.md) · [104 份资料清单](D:/resnetcnn/experiment-archive/manifest.csv) · [GitHub 固定版本 d3a3eac](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9) · [远端清单](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/manifest.csv)

下表优先链接到已归档的结果。C/D、D/E、F3 的整网周期表和 G6～G9 的数据保存在各自的开发分支，下面的阶段目录表列出了对应入口。

| 想查什么 | 首选报告 | 直接核对数据 |
|---|---|---|
| P7-O 整网基准 | [P7-O 整网验证](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_O_full_network.md) | [运行摘要](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P7_O_2026-12-03_103036/summary.txt) · [归档日志](D:/resnetcnn/experiment-archive/P7/P7-O/simulate.log) |
| P8-B → C → D 四位置权重复用 | [P8 四位置权重复用整网实验总结](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/P8%20四位置权重复用整网实验总结.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/d849aa050abd91861474fb539b606e82505bfc82/doc/P8%20%E5%9B%9B%E4%BD%8D%E7%BD%AE%E6%9D%83%E9%87%8D%E5%A4%8D%E7%94%A8%E6%95%B4%E7%BD%91%E5%AE%9E%E9%AA%8C%E6%80%BB%E7%BB%93.md) | [B/C 周期](D:/resnetcnn/experiment-archive/P8/BC/P7-O/p8bc_p7o_cycles.csv) · [C/D 周期](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8cd-p7o/p8cd_p7o_cycles.csv) |
| P8-E 在 layer4.1.conv1 引入激活窗口复用 | [P8E 实验总结](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/P8E实验总结.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/P8E/P8E%E5%AE%9E%E9%AA%8C%E6%80%BB%E7%BB%93.md) | [D/E 整网周期](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8de-p7o/p8de_p7o_cycles.csv) |
| P8-F 在 layer3.1 两层卷积验证联合复用 | [前期进度](D:/resnetcnn/experiments/p8f_tile/P8F/reports/P8F_实验进度.md) · [F1–F3 最终报告](D:/resnetcnn/experiments/p8f_tile/P8F/reports/P8F_F1-F3_实测与整网加速.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02/reports/P8F_F1-F3_%E5%AE%9E%E6%B5%8B%E4%B8%8E%E6%95%B4%E7%BD%91%E5%8A%A0%E9%80%9F.md) | [三条整网路径](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f3.pi7A8E/network_comparison.csv) · [conv1 整层周期](D:/resnetcnn/experiment-archive/P8/F/conv1_full/p8f_layer31_conv1_full_cycles.csv) |
| G1–G5 比较 1×4 和 2×2 | [G1～G5 综合报告](D:/resnetcnn/experiment-archive/P8/G/P8G_实验报告.md) · [远端综合报告](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/G/P8G_%E5%AE%9E%E9%AA%8C%E6%8A%A5%E5%91%8A.md) · [G5 单项报告](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/README.md) | [整层周期](D:/resnetcnn/experiments/p8g_tile/P8G5/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_layer31_conv1_full_cycles.csv) · [G5 仿真日志](D:/resnetcnn/experiment-archive/P8/G/G5_conv1_full/sim.log) |
| G6 公平 OOC，G7–G9 跳过无效组 | [G6–G9 综合报告](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/P8G6_G7_G8_G9_实验报告.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/7b89ce45cab56684714ddeefe30b617928a2575a/reports/P8G6_G7_G8_G9_%E5%AE%9E%E9%AA%8C%E6%8A%A5%E5%91%8A.md) | [G6b 资源与时序](D:/resnetcnn/experiments/p8g_tile/P8G6/reports/p8g6_layer31_ooc_20261229_233551_183/comparison.csv) · [右下角四组周期](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/p8g9_layer31_tile/20261230_002124/p8g9_tile_perf.csv) |
| P9 PS/PL 联调和实板验证 | [12.28 上板实验汇报](D:/resnetcnn/experiment-archive/P9/reports/12.28_Zynq_ResNet18上板实验汇报.docx) · [P9D 说明](C:/Users/Admin/.codex/worktrees/P9D/fpga-accelerator/ps/smart_sl/p9d/README.md) | [整层 JTAG 日志](D:/resnetcnn/experiment-archive/P9/D/board/jtag_p9d_full_20261227_203018_666.log) · [DDR 读回](D:/resnetcnn/experiment-archive/P9/D/board/outputs_full.csv) |

### experiment-archive 分阶段查找

本机根目录为 [D:/resnetcnn/experiment-archive](D:/resnetcnn/experiment-archive)。下表第二列给出相对这个根目录的路径，点击即可打开本地目录。第三列链接到固定提交，便于换电脑或复核论文中的数据。`P7-N` 表示后半网，`P7-O` 表示整网。

| 实验阶段 | 本地归档路径 | 远端记录与取数说明 |
|---|---|---|
| Baseline · 复现与整层基准 | [Baseline/upstream/results](D:/resnetcnn/experiment-archive/Baseline/upstream/results) · [Baseline/upstream/conv_results](D:/resnetcnn/experiment-archive/Baseline/upstream/conv_results) · [Baseline/layer1](D:/resnetcnn/experiment-archive/Baseline/layer1) | [10 组回归与 3 组卷积](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/Baseline/upstream) · [392 Tile 原表](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/Baseline/layer1/layer1_baseline_tiles.csv) · [周期汇总](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/Baseline/layer1/layer1_baseline_summary.csv) |
| P2 · 地址优化 | [P2/original](D:/resnetcnn/experiment-archive/P2/original) · [P2/addr_opt](D:/resnetcnn/experiment-archive/P2/addr_opt) | [原版和优化版日志](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P2)，分别覆盖 1、8、392 个 Tile。 |
| P7-O · 整网基准 | [P7/P7-O](D:/resnetcnn/experiment-archive/P7/P7-O) | [仿真日志](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P7/P7-O/simulate.log) · [P7-O 验证说明](https://github.com/magictrees25/fpga-accelerator/blob/7d1e419d842a3f0e1657e89775fc8b8894ca34a7/doc/ResNet18_FPGA_P7_O_full_network.md) |
| P8-A/B · 流水线 | [P8/AB/layer4](D:/resnetcnn/experiment-archive/P8/AB/layer4) · [P8/B/layer4](D:/resnetcnn/experiment-archive/P8/B/layer4) | [同轮 A/B 日志](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/AB/layer4) · [周期表](https://github.com/magictrees25/fpga-accelerator/blob/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/P8AB_layer4_full_20261207_152933_27396/cycle_summary.csv) |
| P8-C · layer4.0.conv2 | [P8/C/conv2_tile](D:/resnetcnn/experiment-archive/P8/C/conv2_tile) · [P8/C/conv2_8tiles](D:/resnetcnn/experiment-archive/P8/C/conv2_8tiles) · [P8/C/conv2_full](D:/resnetcnn/experiment-archive/P8/C/conv2_full) · [P8/C/block](D:/resnetcnn/experiment-archive/P8/C/block) | [整层原表](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/C/conv2_full/reuse4_full.csv) · [残差块汇总](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/C/block/p8c_block_summary.csv) |
| P8-B/C · 两条路径对照 | [P8/BC/P7-N](D:/resnetcnn/experiment-archive/P8/BC/P7-N) · [P8/BC/P7-O](D:/resnetcnn/experiment-archive/P8/BC/P7-O) | [后半网](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/BC/P7-N) · [整网周期](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/BC/P7-O/p8bc_p7o_cycles.csv) · [整网 logits](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/BC/P7-O/p8bc_p7o_logits.csv) |
| P8-D · layer4.1.conv1 | [P8/D/conv1_tile](D:/resnetcnn/experiment-archive/P8/D/conv1_tile) · [P8/D/conv1_8tiles](D:/resnetcnn/experiment-archive/P8/D/conv1_8tiles) · [P8/D/conv1_full](D:/resnetcnn/experiment-archive/P8/D/conv1_full) · [P8/D/block](D:/resnetcnn/experiment-archive/P8/D/block) | [整层原表](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/D/conv1_full/p8d_layer41_conv1_full.csv) · [残差块](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/D/block) |
| P8-C/D · 两条路径对照 | [P8/CD/P7-N](D:/resnetcnn/experiment-archive/P8/CD/P7-N) · [P8/CD/P7-O](D:/resnetcnn/experiment-archive/P8/CD/P7-O) | [VCS 日志](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/CD) · [后半网原表](https://github.com/magictrees25/fpga-accelerator/tree/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/P8CD_P7N_VCS_20261216) · [整网原表](https://github.com/magictrees25/fpga-accelerator/tree/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/p8cd-p7o) |
| P8-E · layer4.1.conv1 | [P8/E/conv1_8tiles](D:/resnetcnn/experiment-archive/P8/E/conv1_8tiles) · [P8/E/conv1_full](D:/resnetcnn/experiment-archive/P8/E/conv1_full) · [P8/E/block](D:/resnetcnn/experiment-archive/P8/E/block) | [仿真日志](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/E) · [E 的单 Tile、整层和残差块原表](https://github.com/magictrees25/fpga-accelerator/tree/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/P8E) |
| P8-D/E · 两条路径对照 | [P8/DE/P7-N](D:/resnetcnn/experiment-archive/P8/DE/P7-N) · [P8/DE/P7-O](D:/resnetcnn/experiment-archive/P8/DE/P7-O) | [VCS 日志](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/DE) · [后半网原表](https://github.com/magictrees25/fpga-accelerator/tree/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/p8de_p7n) · [整网原表](https://github.com/magictrees25/fpga-accelerator/tree/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/p8de-p7o) |
| P8-F · layer3.1.conv1 | [P8/F/conv1_tile](D:/resnetcnn/experiment-archive/P8/F/conv1_tile) · [P8/F/conv1_8tiles](D:/resnetcnn/experiment-archive/P8/F/conv1_8tiles) · [P8/F/conv1_full](D:/resnetcnn/experiment-archive/P8/F/conv1_full) | [512 Tile 原表](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/F/conv1_full/p8f_layer31_conv1_full.csv) · [A/B/C 周期汇总](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/F/conv1_full/p8f_layer31_conv1_full_cycles.csv) · [VCS 日志](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/F/conv1_full/sim.log) |
| P8-F · conv2 与残差块 | [P8/F/conv2_8tiles](D:/resnetcnn/experiment-archive/P8/F/conv2_8tiles) · [P8/F/block_AA_BA_CA](D:/resnetcnn/experiment-archive/P8/F/block_AA_BA_CA) · [P8/F/block_CA_CB_CC](D:/resnetcnn/experiment-archive/P8/F/block_CA_CB_CC) | [前期验证日志](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/F) · [F1～F3 对照和整网数据](https://github.com/magictrees25/fpga-accelerator/tree/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02/reports/p8f_followup) |
| P8-G1～G5 · 形状对照 | [P8/G](D:/resnetcnn/experiment-archive/P8/G) · [P8/G/G5_conv1_full](D:/resnetcnn/experiment-archive/P8/G/G5_conv1_full) | [综合报告](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/G/P8G_%E5%AE%9E%E9%AA%8C%E6%8A%A5%E5%91%8A.md) · [G5 整层日志](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/G/G5_conv1_full/sim.log) · [G5 整层周期表](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_layer31_conv1_full_cycles.csv) |
| P9A · 单 Tile | [P9/A/board](D:/resnetcnn/experiment-archive/P9/A/board) | [两份 JTAG 日志与读回表](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P9/A/board) |
| P9B · 八 Tile 与预期超时 | [P9/B/board](D:/resnetcnn/experiment-archive/P9/B/board) · [P9/B/implementation](D:/resnetcnn/experiment-archive/P9/B/implementation) | [正常和超时验证](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P9/B/board) · [实现报告](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P9/B/implementation) |
| P9C · DDR 单 Tile | [P9/C/board](D:/resnetcnn/experiment-archive/P9/C/board) · [P9/C/axi_sim](D:/resnetcnn/experiment-archive/P9/C/axi_sim) · [P9/C/implementation](D:/resnetcnn/experiment-archive/P9/C/implementation) | [实板、AXI 仿真与实现报告](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P9/C) |
| P9D · layer4.0.conv2 整层 | [P9/D/board](D:/resnetcnn/experiment-archive/P9/D/board) · [P9/D/axi_sim](D:/resnetcnn/experiment-archive/P9/D/axi_sim) · [P9/D/implementation](D:/resnetcnn/experiment-archive/P9/D/implementation) | [实板日志](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P9/D/board/jtag_p9d_full_20261227_203018_666.log) · [实板 25,088 行](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P9/D/board/outputs_full.csv) · [AXI 仿真表](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P9/D/axi_sim/sim_outputs_full.csv) · [时序与资源](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P9/D/implementation) |
| P9 · 系统集成与上板汇报 | [P9/reports](D:/resnetcnn/experiment-archive/P9/reports) | [两份 Word 报告](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P9/reports) |

**沿用开发分支的阶段**　P1 和 P3～P6 的记录见第 7 节。G6b 用 [P8G6 公平 OOC 表](https://github.com/magictrees25/fpga-accelerator/blob/f221b369afd09c575d941c07e8ddc96fde2f940d/reports/p8g6_layer31_ooc_20261229_233551_183/comparison.csv)，G7～G9 用 [P8G7 右下角四组原表](https://github.com/magictrees25/fpga-accelerator/blob/7b89ce45cab56684714ddeefe30b617928a2575a/reports/p8g9_layer31_tile/20261230_002124/p8g9_tile_perf.csv)。归档分支的 `P8/G` 目录只收录 G1～G5 综合报告和 G5 整层日志。

### 主要报告的 Windows 绝对路径

下列路径可直接复制到资源管理器地址栏。P8-E、F 和 G6～G9 的报告保留在各自工作树，G1～G5 综合报告与上板资料优先给出归档路径。

```text
D:\2026PRJ\fpga-ai-accelerator-main\fpga-ai-accelerator-main\doc\P8 四位置权重复用整网实验总结.md
C:\Users\Admin\.codex\worktrees\P9B\fpga-accelerator\reports\P8E\P8E实验总结.md
D:\resnetcnn\experiments\p8f_tile\P8F\reports\P8F_实验进度.md
D:\resnetcnn\experiments\p8f_tile\P8F\reports\P8F_F1-F3_实测与整网加速.md
D:\resnetcnn\experiment-archive\P8\G\P8G_实验报告.md
D:\resnetcnn\experiments\p8g_tile\P8G7\reports\P8G6_G7_G8_G9_实验报告.md
D:\resnetcnn\experiment-archive\P9\reports\12.28_Zynq_ResNet18上板实验汇报.docx
D:\resnetcnn\experiment-archive\P9\D\board\jtag_p9d_full_20261227_203018_666.log
D:\resnetcnn\experiment-archive\P8\F\conv1_full\p8f_layer31_conv1_full_cycles.csv
D:\resnetcnn\experiment-archive\P9\D\board\outputs_full.csv
D:\resnetcnn\experiment-archive\README.md
D:\resnetcnn\experiment-archive\manifest.csv
```

### 三处工程根目录

| 位置 | 当前用途 |
|---|---|
| [D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main) | 原 Git 仓库和主工作树。常用入口有 [Vivado 工程](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.xpr)、[doc](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc)、[reports](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/)、[仿真目录](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim) 和 [ps](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/ps)。 |
| [D:/resnetcnn](D:/resnetcnn) | 实验和交付文件的总目录，根目录没有独立的 Git 仓库。`experiments` 下既有普通实验目录，也有同一仓库的 7 个工作树。另有 1 个独立归档工作树 `experiment-archive`。`output` 保留实板原件。 |
| [C:/Users/Admin/.codex/worktrees](C:/Users/Admin/.codex/worktrees) | 同一仓库另有 5 个工作树在此，每个工程都要进入下一层 `fpga-accelerator`。P8E 汇总和 P9 系列代码在这里。 |

工作树是同一个 Git 仓库在不同文件夹里的检出副本。它们共享提交历史，各自有当前分支和本地生成文件。目录名可以保留旧名字，切换分支后，未跟踪的 CSV、日志、仿真工程也可能留在原地。下文的本地链接按本机绝对路径编写，远端固定版本链接按完整提交号生成。

## 2. 分支与目录对照

本机共检出 **14 个工作树**，其中 13 个在分支上，1 个固定在历史提交。共有 **25 个本地分支、23 个远端分支**，23 对同名分支的提交号一致。只有 `P8G1`、`P9C` 没有同名远端分支。两者的成果仍能在后继分支找到。

### 实验归档分支

| 分支名 | 固定提交 | 当前检出目录 | 查找入口 |
|---|---|---|---|
| [experiment-archive](https://github.com/magictrees25/fpga-accelerator/tree/experiment-archive) | [d3a3eac](https://github.com/magictrees25/fpga-accelerator/tree/d3a3eac589eae05689bb9a2043e0f9d0ed560af9) | [D:/resnetcnn/experiment-archive](D:/resnetcnn/experiment-archive) | [归档说明](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/README.md) · [文件清单与 SHA-256](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/manifest.csv) |

这个分支有独立的提交历史，只存实验资料。下图展示开发分支的继承关系。确定 RTL 版本时，以开发分支和实验记录的运行版本为准。

### P8 优化与 P9 上板的分叉点

```text
P6 / P7  7d1e419
└─ P8-B → P8-C  2437c30
   ├─ P8-D  38ff88c → C/D 整网归档  9b7d855 → P8-E 公共进度  995db55
   │  ├─ P8E  e228e9e（含 E 总结和 D/E 整网表）
   │  └─ P8F  b9ffd09 → P8G1 → P8G2 → … → P8G7（含 G8、G9）
   └─ P9A  d849aa0
      ├─ P9A-SmartSL  b88a7a9
      └─ P9B  ea111ca → P9C 验证快照  b5b42eb → P9D  612058c
```

P8F 和 P8E 共享 [995db55](https://github.com/magictrees25/fpga-accelerator/tree/995db55fd3f77cd6c426fc2ebe700f6aa7d3e7fa) 的历史。P8F 没有继承 P8E 分支末尾的全部报告，所以在 F、G 目录找不到 E 总结时，直接打开上表的 P8E 链接。P9A 与 P8-D 都从 [P8-C](https://github.com/magictrees25/fpga-accelerator/tree/2437c30861c53ccd94a1e87934d0cfa6b3b1060e) 往后发展，P9D 上板用的是 P8-C 核。

### 早期实现到 P8-D

| 分支名 · 点击查看远端 | 固定提交 | 当前检出目录 | 实验范围 |
|---|---|---|---|
| [main](https://github.com/magictrees25/fpga-accelerator/tree/main) | [712ad35](https://github.com/magictrees25/fpga-accelerator/tree/712ad35158a0656e6e1be99369eb0b6630eb5053) | 无独立检出 | 早期基线，含 P1 / P2 报告 |
| [p2-wgt-reader-opt](https://github.com/magictrees25/fpga-accelerator/tree/p2-wgt-reader-opt) | [1b44c69](https://github.com/magictrees25/fpga-accelerator/tree/1b44c69d9fed77f221c65236b46a455d132e48fd) | 无独立检出 | P2.1 权重读取与前期 PPA |
| [p3-line-buffer](https://github.com/magictrees25/fpga-accelerator/tree/p3-line-buffer) | [6b342c5](https://github.com/magictrees25/fpga-accelerator/tree/6b342c580a7b7ac33da520b9fc6ff158177a237d) | 无独立检出 | P3 行缓存，分支末尾已出现 P4 工作 |
| [p4-conv-support](https://github.com/magictrees25/fpga-accelerator/tree/p4-conv-support) | [b118488](https://github.com/magictrees25/fpga-accelerator/tree/b11848898a1e6e29778219785b2a658f3f796f8a) | 无独立检出 | P4 卷积支持、784 Tile |
| [p5-unified-accelerator](https://github.com/magictrees25/fpga-accelerator/tree/p5-unified-accelerator) | [d2c9dfa](https://github.com/magictrees25/fpga-accelerator/tree/d2c9dfad68b4b1c6b9437862d954b15ee34d52ca) | 无独立检出 | P5 统一加速器 |
| [p5-b1-weight-bram-sharing](https://github.com/magictrees25/fpga-accelerator/tree/p5-b1-weight-bram-sharing) | [8f7ba25](https://github.com/magictrees25/fpga-accelerator/tree/8f7ba25c703e10f5ae3eac05fffdb6596ac8b264) | 无独立检出 | P5-B1 权重 BRAM 共享 |
| [p5-b2-activation-bram-sharing](https://github.com/magictrees25/fpga-accelerator/tree/p5-b2-activation-bram-sharing) | [2c5c01f](https://github.com/magictrees25/fpga-accelerator/tree/2c5c01fb5028d7c50847b85e414f2a1d15e7e277) | 无独立检出 | P5-B2 激活 BRAM 共享 |
| [p5-b2-5-timing-opt](https://github.com/magictrees25/fpga-accelerator/tree/p5-b2-5-timing-opt) | [f583302](https://github.com/magictrees25/fpga-accelerator/tree/f5833020023d7bfb5b37e26058cf935078462424) | 无独立检出 | P5-B2-5 时序优化和总结 |
| [p6-ktiling-accum](https://github.com/magictrees25/fpga-accelerator/tree/p6-ktiling-accum) | [7d1e419](https://github.com/magictrees25/fpga-accelerator/tree/7d1e419d842a3f0e1657e89775fc8b8894ca34a7) | 无独立检出 | P6 K 分块累加至 P7-O 整网 |
| [p8-timing-opt](https://github.com/magictrees25/fpga-accelerator/tree/p8-timing-opt) | [9b7d855](https://github.com/magictrees25/fpga-accelerator/tree/9b7d855b33417a0c176d24fa90c7f628eddb218e) | 无独立检出 | P8-A～D，末端含 C/D 整网 CSV |

### P8-E 至 G9

| 分支名 · 点击查看远端 | 固定提交 | 当前检出目录 | 实验范围 |
|---|---|---|---|
| [P8E](https://github.com/magictrees25/fpga-accelerator/tree/P8E) | [e228e9e](https://github.com/magictrees25/fpga-accelerator/tree/e228e9e1db4018132a1e740466353fa68ea8be6a) | [worktrees/P9B/fpga-accelerator](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator) | E 总结、整网归档。目录名为 P9B |
| [P8F](https://github.com/magictrees25/fpga-accelerator/tree/P8F) | [b9ffd09](https://github.com/magictrees25/fpga-accelerator/tree/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02) | 无独立检出 | F1～F3 归档。报告可从下一行的 P8F 目录读取 |
| `P8G1`（仅本地分支） | [5a6b7b8](https://github.com/magictrees25/fpga-accelerator/tree/5a6b7b8dc88dbe5a1654cce80a94472a028c4899) | [experiments/p8f_tile/P8F](D:/resnetcnn/experiments/p8f_tile/P8F) | G1 单 Tile。目录名为 P8F，提交已在 P8G2～G7 历史中 |
| [P8G2](https://github.com/magictrees25/fpga-accelerator/tree/P8G2) | [7cf1e27](https://github.com/magictrees25/fpga-accelerator/tree/7cf1e279c7f19c7a38b0778a3dcc24ddfc6f0596) | [experiments/p8g_tile/P8G2](D:/resnetcnn/experiments/p8g_tile/P8G2) | 内部、右边界和下边界 |
| [P8G3](https://github.com/magictrees25/fpga-accelerator/tree/P8G3) | [7075fb5](https://github.com/magictrees25/fpga-accelerator/tree/7075fb5b07b7629a3ca08267ed9d6c5f208c38d2) | [experiments/p8g_tile/P8G3](D:/resnetcnn/experiments/p8g_tile/P8G3) | 首轮 OOC 资源与时序 |
| [P8G4](https://github.com/magictrees25/fpga-accelerator/tree/P8G4) | [1b2dd09](https://github.com/magictrees25/fpga-accelerator/tree/1b2dd0907861e6d12fba4002729fa1ee57b5357f) | [experiments/p8g_tile/P8G4](D:/resnetcnn/experiments/p8g_tile/P8G4) | 右下角 1×4 / 2×2 对照 |
| [P8G5](https://github.com/magictrees25/fpga-accelerator/tree/P8G5) | [de7ebc4](https://github.com/magictrees25/fpga-accelerator/tree/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f) | [experiments/p8g_tile/P8G5](D:/resnetcnn/experiments/p8g_tile/P8G5) | layer3.1.conv1 整层 VCS |
| [P8G6](https://github.com/magictrees25/fpga-accelerator/tree/P8G6) | [f221b36](https://github.com/magictrees25/fpga-accelerator/tree/f221b369afd09c575d941c07e8ddc96fde2f940d) | [experiments/p8g_tile/P8G6](D:/resnetcnn/experiments/p8g_tile/P8G6) | 同一 RTL 的功能回归和公平 OOC |
| [P8G7](https://github.com/magictrees25/fpga-accelerator/tree/P8G7) | [7b89ce4](https://github.com/magictrees25/fpga-accelerator/tree/7b89ce45cab56684714ddeefe30b617928a2575a) | [experiments/p8g_tile/P8G7](D:/resnetcnn/experiments/p8g_tile/P8G7) | G7、G8、G9 一次四组验证 |

### P9 上板

| 分支名 · 点击查看远端 | 固定提交 | 当前检出目录 | 实验范围 |
|---|---|---|---|
| [P9A](https://github.com/magictrees25/fpga-accelerator/tree/P9A) | [d849aa0](https://github.com/magictrees25/fpga-accelerator/tree/d849aa050abd91861474fb539b606e82505bfc82) | [原始工程根目录](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main) | 原主工作树，PS 端 C 调度 |
| [P9A-SmartSL](https://github.com/magictrees25/fpga-accelerator/tree/P9A-SmartSL) | [b88a7a9](https://github.com/magictrees25/fpga-accelerator/tree/b88a7a9a9c664b680d72d43af97c01e0dd75bc26) | [worktrees/P9A-SmartSL/fpga-accelerator](C:/Users/Admin/.codex/worktrees/P9A-SmartSL/fpga-accelerator) | Smart SL 单 Tile 联调 |
| [P9B](https://github.com/magictrees25/fpga-accelerator/tree/P9B) | [ea111ca](https://github.com/magictrees25/fpga-accelerator/tree/ea111ca2f51e181c83cc7b5e89aa9ece38f5d65e) | 无独立检出 | 8 Tile 和超时测试。P9B 同名目录现在是 P8E |
| `P9C`（仅本地分支） | [ea111ca](https://github.com/magictrees25/fpga-accelerator/tree/ea111ca2f51e181c83cc7b5e89aa9ece38f5d65e) | [worktrees/P9C/fpga-accelerator](C:/Users/Admin/.codex/worktrees/P9C/fpga-accelerator) | HEAD 同 P9B，DDR 修改在工作区。已归档版本见下文 |
| [P9D](https://github.com/magictrees25/fpga-accelerator/tree/P9D) | [612058c](https://github.com/magictrees25/fpga-accelerator/tree/612058c8249a56e13c95ea57497a4a3334393c5b) | [worktrees/P9D/fpga-accelerator](C:/Users/Admin/.codex/worktrees/P9D/fpga-accelerator) | DDR 调度至 layer4.0.conv2 整层 |

另有 [C:/Users/Admin/.codex/worktrees/P9A/fpga-accelerator](C:/Users/Admin/.codex/worktrees/P9A/fpga-accelerator)，停在 [e4f4dfb](https://github.com/magictrees25/fpga-accelerator/tree/e4f4dfb5463bb2f822a947286297d0a3bcf4ca34)，处于分离 HEAD 状态。它保存 P9A 早期单 Tile 调度，当前 `P9A` 分支在 D 盘原始工程。

- **无独立检出** 表示现在没有单独文件夹检出该分支。点击固定提交可以看当时的完整源码。表中的 `experiments/` 相对 `D:/resnetcnn/`，`worktrees/` 相对 `C:/Users/Admin/.codex/`。
- **P9C 特例**　[ea111ca](https://github.com/magictrees25/fpga-accelerator/tree/ea111ca2f51e181c83cc7b5e89aa9ece38f5d65e) 只表示本地分支指针。实际已验证的 P9C 看 [b5b42eb（P9D 的父提交）](https://github.com/magictrees25/fpga-accelerator/tree/b5b42eb8c3a38d6c4bc81f294cefffe1836cec82)。本地 8 个修改文件和 7 个未跟踪文件与该提交对应内容逐一比对，统一换行后全部相同。
- **标签**　[P5-B2-3-PASS](https://github.com/magictrees25/fpga-accelerator/tree/P5-B2-3-PASS) 在本地和远端都存在，指向 [5506eda](https://github.com/magictrees25/fpga-accelerator/tree/5506eda0ec229b02c0abea5398aba4e2af900dec)。本地标签 `p7-verified` 指向 [7d1e419](https://github.com/magictrees25/fpga-accelerator/tree/7d1e419d842a3f0e1657e89775fc8b8894ca34a7)，远端可用同一提交的 `p6-ktiling-accum` 分支。

## 3. P8-A 至 P8-E｜从权重复用到激活窗口复用

### A、B、C、D

| 阶段 | 说明与工程位置 | 原始记录 |
|---|---|---|
| A · 原始实现 | [OOC 脚本目录](D:/resnetcnn/experiments/p8a_ooc) | [A 布线报告](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8A_layer4_ooc_20261203_105256_14320) |
| B · 后处理流水线 | [重定标流水线说明](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P8_B_requant_pipeline.md) · [实验副本](D:/resnetcnn/experiments/p8b_post_pipeline) | [A/B 周期表](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8AB_layer4_full_20261207_152933_27396/cycle_summary.csv) · [B 整层仿真](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8B_layer4_full_20261203_115334_22692) · [B 布线](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8B_layer4_ooc_20261203_113635_21544) |
| C · layer4.0.conv2 四位置权重复用 | [单层记录](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P8_C_layer4_0_conv2_reuse4.md) · [12.11 后半网](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/12.11P8-C%20后半网实验记录.md) · [12.14 组会](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_P8-C_四位置权重复用_组会汇报_2026-12-14.md) | [8 Tile](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8c_8tiles/behav/xsim/reuse4_8tiles.csv) · [整层](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8c_full/behav/xsim/reuse4_full.csv) · [残差块](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8c_block/behav/xsim/p8c_block_summary.csv) · [卷积 OOC](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8BC_conv2_ooc_20261208_142552_15216/comparison.csv) · [块 OOC](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8BC_layer4_0_block_ooc_20261208_163819_4164/comparison.csv) |
| B/C · 后半网与整网 | 原工程 `fpga_ai_accelerator.sim` 下的 XSim 输出 | [P7-N 周期](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8bc_p7n/behav/xsim/p8bc_p7n_cycles.csv) · [P7-O 周期](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8bc_p7o/behav/xsim/p8bc_p7o_cycles.csv) · [P7-O logits](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8bc_p7o/behav/xsim/p8bc_p7o_logits.csv) |
| D · 扩展到 layer4.1.conv1 | [D 功能提交](https://github.com/magictrees25/fpga-accelerator/tree/38ff88c135e0d7a904067a17c823992b933f33bf) · [8 Tile 交接](D:/resnetcnn/P8D_layer4_1_conv1_8tiles_实验交接.md) · [B/C/D 总结](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/P8%20四位置权重复用整网实验总结.md) | [单 Tile](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8d_layer41_tile/behav/xsim/p8d_layer41_tile_perf.csv) · [8 Tile](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8d_layer41_conv1_8tiles/behav/xsim/p8d_layer41_conv1_8tiles.csv) · [整层](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8d_layer41_conv1_full/behav/xsim/p8d_layer41_conv1_full.csv) · [残差块](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim/sim_p8d_layer41_block/behav/xsim/p8d_layer41_block.csv) |
| C/D · P7-N 后半网 | [原工程 VCS 日志](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8CD_P7N_VCS_20261216/sim.log) | [周期](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8CD_P7N_VCS_20261216/p8cd_p7n_cycles.csv) · [logits](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8CD_P7N_VCS_20261216/p8cd_p7n_logits.csv) · [远端归档](https://github.com/magictrees25/fpga-accelerator/tree/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/P8CD_P7N_VCS_20261216) |
| C/D · P7-O 整网 | [原工程 VCS 日志](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/p8cd-p7o/sim.log) | [周期](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8cd-p7o/p8cd_p7o_cycles.csv) · [logits](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8cd-p7o/p8cd_p7o_logits.csv) · [远端归档](https://github.com/magictrees25/fpga-accelerator/tree/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/p8cd-p7o) |

**日志与原表配对**　`P9A` 工作树保留了 C/D 和 D/E 的原始 `sim.log`。如果旧链接失效，直接查 [C/D 归档日志](D:/resnetcnn/experiment-archive/P8/CD) 和 [D/E 归档日志](D:/resnetcnn/experiment-archive/P8/DE)。相应 CSV 可从 `P8E` 工作树读取，也可从第 1 节表格打开固定版本。

### E · layer4.1.conv1 横向 1×4 权重与激活联合复用

- **版本和报告**　[C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator) · [P8E 实验总结](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/P8E实验总结.md) · [单 Tile 实验报告](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/P8-E_1x4_单Tile实验报告.md) · [远端报告目录](https://github.com/magictrees25/fpga-accelerator/tree/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/P8E)。
- **本机实验文件**　[p8e_tile](D:/resnetcnn/experiments/p8e_tile) 放[方案](D:/resnetcnn/experiments/p8e_tile/P8-E_1x4_单Tile实验方案.md)、预检脚本、[OOC 输出](D:/resnetcnn/experiments/p8e_tile/p8e_ooc_20261222_104948)和 VCS 打包文件。生成的[单 Tile XPR](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/verification_results/p8e_layer41_tile.sim/p8e_layer41_tile.xpr)仍在原始工程 `verification_results` 下。

| 范围 | 结果 | 补充记录 |
|---|---|---|
| 单 Tile 与 8 Tile | [单 Tile 周期](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/p8e_layer41_tile_perf.csv) · [8 Tile](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/p8e_layer41_conv1_8tiles.csv) | [D/E OOC](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/comparison.csv) · [时序报告](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/p8e_routed_timing.rpt) |
| conv1 整层 | [逐 Tile CSV](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/layer41_conv1_full_vcs/p8e_layer41_conv1_full.csv) | [VCS 日志](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8E/layer41_conv1_full_vcs/sim.log) |
| layer4.1 残差块 | [周期](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/p8e_layer41_block/p8e_layer41_block_cycles.csv) · [逐 Tile](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/P8E/p8e_layer41_block/p8e_layer41_block_tiles.csv) | [VCS 日志](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8E/p8e_layer41_block/sim.log) |
| D/E 后半网 | [P7-N 周期](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8de_p7n/p8de_p7n_cycles.csv) · [logits](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8de_p7n/p8de_p7n_logits.csv) | [VCS 日志](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/p8de_p7n/sim.log) |
| D/E 整网 | [P7-O 周期](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8de-p7o/p8de_p7o_cycles.csv) · [logits](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8de-p7o/p8de_p7o_logits.csv) | [VCS 日志](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/p8de-p7o/sim.log) · [远端数据](https://github.com/magictrees25/fpga-accelerator/tree/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/p8de-p7o) |

## 4. P8-F｜layer3.1 两层卷积、残差块和整网

[D:/resnetcnn/experiments/p8f_tile/P8F](D:/resnetcnn/experiments/p8f_tile/P8F) 当前检出 `P8G1`，仍保留 F 的报告和本地仿真文件。要读 F 当时的代码可直接看 [P8F 固定版本](https://github.com/magictrees25/fpga-accelerator/tree/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02)。[P8F_实验进度.md](D:/resnetcnn/experiments/p8f_tile/P8F/reports/P8F_实验进度.md) 记录前期单层、残差块与 OOC，[P8F_F1-F3_实测与整网加速.md](D:/resnetcnn/experiments/p8f_tile/P8F/reports/P8F_F1-F3_实测与整网加速.md) 给出后续最终结果。

F 的 A、B、C 分别为逐位置加载、只复用权重、联合复用权重与激活。A/A 等组合依次表示 conv1 和 conv2。

| 子实验 | 工程或报告 | 原始数据 |
|---|---|---|
| conv1 单 Tile | [三组方案](D:/resnetcnn/experiments/p8f_tile/P8-F_layer3.1.conv1_单Tile三组对照实验方案.md) · [XPR](D:/resnetcnn/experiments/p8f_tile/P8F/verification_results/p8f_layer31_tile.sim/p8f_layer31_tile.xpr) | [性能表](D:/resnetcnn/experiments/p8f_tile/P8F/verification_results/p8f_layer31_tile.sim/p8f_layer31_tile.sim/sim_p8f_layer31_tile/behav/xsim/p8f_layer31_tile_perf.csv) |
| conv1 八 Tile | [独立 Vivado 工程](D:/resnetcnn/experiments/p8f_8tiles/p8f_8tiles.xpr) | [逐 Tile 表](D:/resnetcnn/experiments/p8f_8tiles/p8f_8tiles.sim/sim_1/behav/xsim/p8f_layer31_conv1_8tiles.csv) |
| conv1 整层 | [VCS 套件](D:/resnetcnn/experiments/p8f_layer31_full) · 原始工程保留源文件，[归档副本](D:/resnetcnn/experiment-archive/P8/F/conv1_full)已上传 | [周期表](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8F/p8f_layer31_full/p8f_layer31_conv1_full_cycles.csv) · [逐 Tile](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8F/p8f_layer31_full/p8f_layer31_conv1_full.csv) · [日志](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8F/p8f_layer31_full/sim.log) |
| 固定 conv2 为 A | [残差块套件](D:/resnetcnn/experiments/p8f_layer31_block) | [A/A、B/A、C/A 周期](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_layer31_block/p8f_layer31_block_cycles.csv) |
| conv2 八 Tile 与双层联合复用 | [八 Tile 套件](D:/resnetcnn/experiments/p8f_layer31_conv2_8tiles) · [残差块套件](D:/resnetcnn/experiments/p8f_layer31_conv2_block) | [八 Tile 周期](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_layer31_conv2_8tiles/p8f_layer31_conv2_8tiles_cycles.csv) · [含 C/C 的块周期](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_layer31_conv2_block/p8f_layer31_conv2_block_cycles.csv) |
| 100 MHz 单 Tile OOC | [A/B/C 资源说明](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_layer31_ooc_xc7z020_100mhz/README.md) · [构建目录](D:/resnetcnn/experiments/p8f_layer31_ooc) | [器件 xc7z020 对照](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_layer31_ooc_xc7z020_100mhz/comparison.csv) |
| F1 · 独立残差块 | [F1 小结](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f1.yr3y0R/summary.md)，只补跑 B/B，沿用历史 A/A、C/C | [三组比较](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f1.yr3y0R/block/comparison.csv) · [B/B 日志](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f1.yr3y0R/block/sim.log) |
| F2 · 上下游串联 | [F2 小结](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f2.mqmMcA/summary.md) | [交接边界](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f2.mqmMcA/chain/boundaries.csv) · [周期](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f2.mqmMcA/chain/cycles.csv) |
| F3 · 整网 | [F3 小结](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f3.pi7A8E/summary.md)，复用历史 E，只跑 F_AA 和 F_CC | [整网对照](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f3.pi7A8E/network_comparison.csv) · [AA 原始目录](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f3.pi7A8E/net_aa) · [CC 原始目录](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f3.pi7A8E/net_cc) · [远端对照](https://github.com/magictrees25/fpga-accelerator/blob/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02/reports/p8f_followup/f3.pi7A8E/network_comparison.csv) |

[F1–F3 方案](D:/resnetcnn/experiments/p8f_tile/P8-F_后续实验方案_BB对照_上下游串联_整网验证.md)和[仿真打包目录](D:/resnetcnn/experiments/p8f_followup)用于追溯运行方法。F3 原表把两条新增路径的 `revision` 记作 `11923fc+uncommitted`。[b9ffd09](https://github.com/magictrees25/fpga-accelerator/tree/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02) 是归档提交，引用时保留原表的运行版本字段。

## 5. P8-G｜空间形状、边界与无效组跳过

[p8g_tile 总目录](D:/resnetcnn/experiments/p8g_tile) 下是 G2～G7 工作树和[G1 方案](D:/resnetcnn/experiments/p8g_tile/P8-G1_layer3.1.conv1_1x4与2x2单Tile对照实验方案.md)、[G6～G9 方案](D:/resnetcnn/experiments/p8g_tile/P8-G6_G7_公平OOC与2x2无效组跳过_右下角单Tile实验方案.md)等文件。G1 的工作树在 [p8f_tile/P8F](D:/resnetcnn/experiments/p8f_tile/P8F)。先读[G1～G5 归档报告](D:/resnetcnn/experiment-archive/P8/G/P8G_实验报告.md)（[原件](D:/resnetcnn/experiments/p8g_tile/P8G5/reports/P8G_实验报告.md)）与[G6～G9 综合报告](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/P8G6_G7_G8_G9_实验报告.md)。

| 阶段 | 实验与本机入口 | 单项报告 | 数据 |
|---|---|---|---|
| G1 | 1×4 / 2×2 单 Tile · [XPR](D:/resnetcnn/experiments/p8f_tile/P8F/verification_results/p8g1_layer31_tile.sim/p8g1_layer31_tile.xpr) | [README](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8g1_layer31_tile/20261229_132039/README.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/5a6b7b8dc88dbe5a1654cce80a94472a028c4899/reports/p8g1_layer31_tile/20261229_132039/README.md) | [p8g1_tile_perf.csv](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8g1_layer31_tile/20261229_132039/p8g1_tile_perf.csv) |
| G2 | 内部、右边、下边，首末通道组 · [XPR](D:/resnetcnn/experiments/p8g_tile/P8G2/verification_results/p8g2_layer31_tile.sim/p8g2_layer31_tile.xpr) | [README](D:/resnetcnn/experiments/p8g_tile/P8G2/reports/p8g2_layer31_tile/20261229_140038/README.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/7cf1e279c7f19c7a38b0778a3dcc24ddfc6f0596/reports/p8g2_layer31_tile/20261229_140038/README.md) | [p8g2_tile_perf.csv](D:/resnetcnn/experiments/p8g_tile/P8G2/reports/p8g2_layer31_tile/20261229_140038/p8g2_tile_perf.csv) |
| G3 | 首轮单 Tile OOC · [布线目录](D:/resnetcnn/experiments/p8g_tile/P8G3/reports/p8g3_layer31_ooc_20261229_191113) | [README](D:/resnetcnn/experiments/p8g_tile/P8G3/reports/p8g3_layer31_ooc_20261229_191113/README.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/7075fb5b07b7629a3ca08267ed9d6c5f208c38d2/reports/p8g3_layer31_ooc_20261229_191113/README.md) | [comparison.csv](D:/resnetcnn/experiments/p8g_tile/P8G3/reports/p8g3_layer31_ooc_20261229_191113/comparison.csv) |
| G4 | 右下角两个通道组 · [XPR](D:/resnetcnn/experiments/p8g_tile/P8G4/verification_results/p8g4_layer31_tile.sim/p8g4_layer31_tile.xpr) | [README](D:/resnetcnn/experiments/p8g_tile/P8G4/reports/p8g4_layer31_tile/20261229_194405/README.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/1b2dd0907861e6d12fba4002729fa1ee57b5357f/reports/p8g4_layer31_tile/20261229_194405/README.md) | [p8g4_tile_perf.csv](D:/resnetcnn/experiments/p8g_tile/P8G4/reports/p8g4_layer31_tile/20261229_194405/p8g4_tile_perf.csv) |
| G5 | layer3.1.conv1 整层 VCS · [仿真日志](D:/resnetcnn/experiments/p8g_tile/P8G5/reports/p8g5/p8g5-layer31-full.T7MF9r/sim.log) | [README](D:/resnetcnn/experiments/p8g_tile/P8G5/reports/p8g5/p8g5-layer31-full.T7MF9r/README.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/README.md) | [p8g5_layer31_conv1_full_cycles.csv](D:/resnetcnn/experiments/p8g_tile/P8G5/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_layer31_conv1_full_cycles.csv) |
| G6a | 同一 RTL 的形状回归 · [XPR](D:/resnetcnn/experiments/p8g_tile/P8G6/verification_results/p8g6_layer31_tile.sim/p8g6_layer31_tile.xpr) | [README](D:/resnetcnn/experiments/p8g_tile/P8G6/reports/p8g6_layer31_tile/20261229_231352/README.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/f221b369afd09c575d941c07e8ddc96fde2f940d/reports/p8g6_layer31_tile/20261229_231352/README.md) | [p8g6_tile_perf.csv](D:/resnetcnn/experiments/p8g_tile/P8G6/reports/p8g6_layer31_tile/20261229_231352/p8g6_tile_perf.csv) |
| G6b | 100 MHz 公平 OOC · [布线目录](D:/resnetcnn/experiments/p8g_tile/P8G6/reports/p8g6_layer31_ooc_20261229_233551_183) | [README](D:/resnetcnn/experiments/p8g_tile/P8G6/reports/p8g6_layer31_ooc_20261229_233551_183/README.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/f221b369afd09c575d941c07e8ddc96fde2f940d/reports/p8g6_layer31_ooc_20261229_233551_183/README.md) | [comparison.csv](D:/resnetcnn/experiments/p8g_tile/P8G6/reports/p8g6_layer31_ooc_20261229_233551_183/comparison.csv) |
| G7～G9 | [G9 联合仿真 XPR](D:/resnetcnn/experiments/p8g_tile/P8G7/verification_results/p8g9_layer31_tile.sim/p8g9_layer31_tile.xpr) · [运行目录](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/p8g9_layer31_tile/20261230_002124) | [G6～G9 报告](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/P8G6_G7_G8_G9_实验报告.md) | [四组周期](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/p8g9_layer31_tile/20261230_002124/p8g9_tile_perf.csv) · [分组](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/p8g9_layer31_tile/20261230_002124/p8g9_groups.csv) · [分段](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/p8g9_layer31_tile/20261230_002124/p8g9_segments.csv) · [读回](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/p8g9_layer31_tile/20261230_002124/p8g9_readback.csv) |
| G10 | 完整区域、右边界、下边界 B/C/D/E | [实验方案](D:/resnetcnn/experiments/p8g_tile/P8-G10_layer3.1.conv1_完整区域、右边界和下边界_BCDE四组对照实验方案.md) · [预检脚本](D:/resnetcnn/experiments/p8g_tile/check_p8g10_tile.py) | 本次仅查到方案与脚本，未找到实测报告或同名分支。 |

**G7、G8、G9 共用 `P8G7` 的一次联合仿真。** 目标是 `layer3.1.conv1` 右下角 `(12,12)`、输出通道 0～7。可用[仿真日志](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/p8g9_layer31_tile/20261230_002124/vivado_xsim.log)、[对齐波形图](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/p8g9_layer31_tile/20261230_002124/p8g9_wave_aligned.png)、[原始 VCD](D:/resnetcnn/experiments/p8g_tile/P8G7/reports/p8g9_layer31_tile/20261230_002124/p8g9_wave.vcd)和[远端归档](https://github.com/magictrees25/fpga-accelerator/tree/7b89ce45cab56684714ddeefe30b617928a2575a/reports/p8g9_layer31_tile/20261230_002124)复核。

| 阶段 | 组别 | 空间组处理 | start → done（拍） |
|---|---|---|---:|
| 基线 | B | 常规 2×2，保留中心屏蔽 | 45,281 |
| G7 | C | 跳过空组装载 | 26,081 |
| G8 | D | 跳过空组装载与计算 | 11,393 |
| G9 | E | 再跳过空组后处理和写回 | 11,321 |

**论文取数边界**

- **形状收益** 用 G5。512 个 Tile 的 `sum_start_to_done` 由 24,232,448 降到 23,183,872 拍，降幅 4.3272%。按 `first_start_to_last_readback` 计算则为 4.3135%。两者均节省 1,048,576 拍。
- **形状硬件代价** 用 G6b。相同 RTL 和约束下，2×2 比 1×4 少 6 个 LUT。G3 是早期实现对照。G6b 尚未测出 G9 新增跳过逻辑的资源代价。
- **跳过收益** 目前 B → E 的 74.9983% 仅适用于上述右下角单 Tile。G5 整层对比的是两种形状，没有引入 G9 跳过逻辑。G2 的边界结果也只覆盖形状对照。

## 6. P9｜PS 调度、Smart SL 实板与 DDR

[PS 端集成交接](D:/resnetcnn/Zynq_PS端集成交接.md) · [早期系统方案](D:/2026PRJ/resnet_ps/组会汇报_20261218_ResNet18系统方案.md) · [系统集成汇报](D:/resnetcnn/output/Zynq_ResNet18系统集成汇报.docx) · [12.28 上板实验汇报](D:/resnetcnn/output/12.28_Zynq_ResNet18上板实验汇报.docx)

| 阶段 | 代码或实验说明 | 构建与板上产物 | 已核对的硬件结果 |
|---|---|---|---|
| P9A | 原始工程 [ps/p9a_tile.c](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/ps/p9a_tile.c) · [头文件](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/ps/p9a_tile.h) | [PS 目录](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/ps) · [XSim 入口](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/verification/run_p9a_tile_xsim.ps1) · [调度测试](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/tb/tb_p9a_tile_scheduler.sv) | 单 Tile 调度基础，上板记录见下一行。 |
| P9A-SmartSL | [Smart SL 代码](C:/Users/Admin/.codex/worktrees/P9A-SmartSL/fpga-accelerator/ps/smart_sl) | [P9A_SmartSL](D:/resnetcnn/output/P9A_SmartSL) · [输出](D:/resnetcnn/output/P9A_SmartSL/outputs.csv) | [最终 JTAG 日志](D:/resnetcnn/output/P9A_SmartSL/jtag_20261226_212203.log)，128/128，HARDWARE PASS。 |
| P9B | [固定版 ps/smart_sl](https://github.com/magictrees25/fpga-accelerator/tree/ea111ca2f51e181c83cc7b5e89aa9ece38f5d65e/ps/smart_sl) | [P9B_SmartSL](D:/resnetcnn/output/P9B_SmartSL) · [XPR](D:/resnetcnn/output/P9B_SmartSL/vivado/p9b.xpr) · [正常输出](D:/resnetcnn/output/P9B_SmartSL/outputs_normal.csv) · [超时输出](D:/resnetcnn/output/P9B_SmartSL/outputs_timeout.csv) | [8 Tile 正常](D:/resnetcnn/output/P9B_SmartSL/jtag_normal_20261227_150033_133.log)，1,024/1,024。[第二 Tile 超时测试](D:/resnetcnn/output/P9B_SmartSL/jtag_timeout_20261227_150041_503.log)按预期 PASS。 |
| P9C | [本地 DDR 说明](C:/Users/Admin/.codex/worktrees/P9C/fpga-accelerator/ps/smart_sl/p9c/README.md) · [已提交版](https://github.com/magictrees25/fpga-accelerator/blob/b5b42eb8c3a38d6c4bc81f294cefffe1836cec82/ps/smart_sl/p9c/README.md) | [P9C_SmartSL](D:/resnetcnn/output/P9C_SmartSL) · [XPR](D:/resnetcnn/output/P9C_SmartSL/vivado/p9c.xpr) · [输出](D:/resnetcnn/output/P9C_SmartSL/outputs_p9c.csv) | [DDR 单 Tile 两组输入](D:/resnetcnn/output/P9C_SmartSL/jtag_p9c_20261227_155155_230.log)，DDR 256/256，HARDWARE PASS。 |
| P9D | [整层调度说明](C:/Users/Admin/.codex/worktrees/P9D/fpga-accelerator/ps/smart_sl/p9d/README.md) · [远端](https://github.com/magictrees25/fpga-accelerator/blob/612058c8249a56e13c95ea57497a4a3334393c5b/ps/smart_sl/p9d/README.md) | [P9D_SmartSL](D:/resnetcnn/output/P9D_SmartSL) · [XPR](D:/resnetcnn/output/P9D_SmartSL/vivado/p9d.xpr) · [8 Tile 输出](D:/resnetcnn/output/P9D_SmartSL/outputs_smoke.csv) · [整层输出](D:/resnetcnn/output/P9D_SmartSL/outputs_full.csv) | [8 Tile 冒烟测试](D:/resnetcnn/output/P9D_SmartSL/jtag_p9d_smoke_20261227_203005_370.log)和[256 Tile 整层](D:/resnetcnn/output/P9D_SmartSL/jtag_p9d_full_20261227_203018_666.log)均 PASS。DDR 有效结果 25,088/25,088。 |

**实板范围为 P9D 的 `layer4.0.conv2` 整层。** 查板上结果用 `jtag_*.log` 和 `outputs_*.csv`。[sim_outputs_full.csv](D:/resnetcnn/output/P9D_SmartSL/sim_outputs_full.csv) 属于 AXI 仿真。P9D 的[资源报告](D:/resnetcnn/output/P9D_SmartSL/utilization.rpt)和[时序报告](D:/resnetcnn/output/P9D_SmartSL/timing.rpt)描述上板系统，P8 的 OOC 表描述独立模块。两种报告应分表引用。 归档时分别放入 [实板读回](D:/resnetcnn/experiment-archive/P9/D/board)、[AXI 仿真](D:/resnetcnn/experiment-archive/P9/D/axi_sim) 和 [实现报告](D:/resnetcnn/experiment-archive/P9/D/implementation)。

## 7. 早期版本与 P7 基线

### Baseline 至 P5

从 [原始工程 doc](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc)、[原始工程 reports](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports) 和 [D 盘分析资料](D:/resnetcnn/analysis) 查早期报告。源码用第 2 节的分支快照定位。 Baseline 的[原始复现报告与验证记录](D:/resnetcnn/experiment-archive/Baseline/upstream)和[逐 Tile 数据](D:/resnetcnn/experiment-archive/Baseline/layer1)也已归档。

| 阶段 | 说明与实验目录 | 结果入口 |
|---|---|---|
| Baseline | [复现与评估](D:/resnetcnn/analysis/fpga_ai_accelerator_复现与评估.md) · [原始复现](D:/resnetcnn/experiments/fpga_ai_baseline) · [10.28 进度](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_卷积加速器_Baseline_进度记录_2026-10-28.md) | [逐周期说明](D:/resnetcnn/analysis/baseline_v1_2026-10-29/Baseline_V1_逐周期数据流与K并行方案.md) · [基准 CSV](D:/resnetcnn/analysis/baseline_v1_2026-10-29/layer1_baseline_summary.csv) |
| P1 | [layer1 Tile](D:/resnetcnn/analysis/layer1_0_conv1_Tile验证说明.md) · [7×7 运行说明](D:/resnetcnn/experiments/conv1_7x7_p1/README_运行说明.md) · [下采样运行说明](D:/resnetcnn/experiments/layer2_downsample_p1/README_运行说明.md) | [P1_K576 资源与时序](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P1_K576) |
| P2 | [读取模块](D:/resnetcnn/experiments/p2_readers_step1/README.md) · [交付与运行](D:/resnetcnn/experiments/p2_full/README_P2_交付与运行.md) | [P2_K576](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P2_K576) · [仿真日志](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/verification_results/P2) |
| P2 地址优化 | [运行说明](D:/resnetcnn/experiments/p2_addr_opt/README_P2地址优化_运行说明.md) · [周期表](D:/resnetcnn/analysis/p2_addr_opt_2026-10-29/layer1_p2_opt_summary.csv) | [首次实现](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P2_ADDR_OPT_K576) · [重跑](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P2_ADDR_OPT_RERUN) · [仿真日志](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/verification_results/P2_ADDR_OPT) |
| P2.1 权重读取 | [周期表](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P2_1_WGT_OPT/layer1_p2_opt_summary.csv) | [P2_1_WGT_OPT](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P2_1_WGT_OPT) |
| P3 行缓存 | [周期表](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P3/layer1_p3_summary.csv) | [P3 实现报告](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P3) |
| P4 卷积支持 | [代码快照](https://github.com/magictrees25/fpga-accelerator/tree/b11848898a1e6e29778219785b2a658f3f796f8a) · [组会讲稿](D:/resnetcnn/P4_组会汇报讲稿_2026-11-22.md) | 本次未定位到独立 P4 实测汇总。讲稿用于追溯背景。 |
| P5 统一加速器 | [P5 总结与 P6 规划](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/P5阶段总结与P6启动规划.md) | [P5 实现报告](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P5) |
| P5-B1 权重共享 | [B1 PASS 记录](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_P5-B1_v1.3/P5_B1_2026-11-15_PASS.md) · [v1.3 文档](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_P5-B1_v1.3) | [P5_B1](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P5_B1) |
| P5-B2 激活共享与时序 | [P5 阶段总结](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/P5阶段总结与P6启动规划.md) | [P5_B2](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P5_B2) · [P5_B2_5A](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P5_B2_5A) |

### P6 至 P7-O

源码集中在 [p6-ktiling-accum 固定版本](https://github.com/magictrees25/fpga-accelerator/tree/7d1e419d842a3f0e1657e89775fc8b8894ca34a7)。P6-A、B1、B2-2 先看[11.17 进度](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6进度_2026-11-17.md)。[P6-B2-3 实验目录](D:/resnetcnn/experiments/p6_b2_3)的最终结论看[11.19 P6 至 P7-B 总结](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6至P7B_阶段进度总结_2026-11-19.md)第 4.1 节，已通过，11.17 的接口问题属于当时的进度。

下列 24 份验证文档在原工程 `doc` 和 `D:/resnetcnn/experiments` 下均有副本，按文本比对内容一致。点击文件名打开原工程文档，点击目录名查看对应实验，最后一列打开实验目录内的副本。

| 阶段 | 原工程 doc 文件名 | experiments 下的目录 | 副本 |
|---|---|---|---|
| P6-B2-4 | [ResNet18_FPGA_P6_B2_4_验证说明_2026-11-18.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6_B2_4_验证说明_2026-11-18.md) | [p6_b2_4](D:/resnetcnn/experiments/p6_b2_4) | [打开](D:/resnetcnn/experiments/p6_b2_4/ResNet18_FPGA_P6_B2_4_验证说明_2026-11-18.md) |
| P6-B2-5 | [ResNet18_FPGA_P6_B2_5_验证说明_2026-11-18.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6_B2_5_验证说明_2026-11-18.md) | [p6_b2_5](D:/resnetcnn/experiments/p6_b2_5) | [打开](D:/resnetcnn/experiments/p6_b2_5/ResNet18_FPGA_P6_B2_5_验证说明_2026-11-18.md) |
| P6-C1 | [ResNet18_FPGA_P6_C1_Cin128_验证说明_2026-11-18.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6_C1_Cin128_验证说明_2026-11-18.md) | [p6_c1_c128](D:/resnetcnn/experiments/p6_c1_c128) | [打开](D:/resnetcnn/experiments/p6_c1_c128/ResNet18_FPGA_P6_C1_Cin128_验证说明_2026-11-18.md) |
| P6-C2 | [ResNet18_FPGA_P6_C2_Cin128整层_验证说明_2026-11-18.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6_C2_Cin128整层_验证说明_2026-11-18.md) | [p6_c2_downsample_full](D:/resnetcnn/experiments/p6_c2_downsample_full) | [打开](D:/resnetcnn/experiments/p6_c2_downsample_full/ResNet18_FPGA_P6_C2_Cin128整层_验证说明_2026-11-18.md) |
| P6-C3 | [ResNet18_FPGA_P6_C3_Cin256_验证说明_2026-11-18.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6_C3_Cin256_验证说明_2026-11-18.md) | [p6_c3_c256](D:/resnetcnn/experiments/p6_c3_c256) | [打开](D:/resnetcnn/experiments/p6_c3_c256/ResNet18_FPGA_P6_C3_Cin256_验证说明_2026-11-18.md) |
| P6-C4 | [ResNet18_FPGA_P6_C4_3x3S2_Cin128_验证说明_2026-11-18.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6_C4_3x3S2_Cin128_验证说明_2026-11-18.md) | [p6_c4_3x3_c128](D:/resnetcnn/experiments/p6_c4_3x3_c128) | [打开](D:/resnetcnn/experiments/p6_c4_3x3_c128/ResNet18_FPGA_P6_C4_3x3S2_Cin128_验证说明_2026-11-18.md) |
| P6-C5 | [ResNet18_FPGA_P6_C5_3x3S2_Cin128整层_验证说明_2026-11-18.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6_C5_3x3S2_Cin128整层_验证说明_2026-11-18.md) | [p6_c5_3x3_full](D:/resnetcnn/experiments/p6_c5_3x3_full) | [打开](D:/resnetcnn/experiments/p6_c5_3x3_full/ResNet18_FPGA_P6_C5_3x3S2_Cin128整层_验证说明_2026-11-18.md) |
| P6-C6 | [ResNet18_FPGA_P6_C6_3x3S2_Cin256_验证说明_2026-11-19.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P6_C6_3x3S2_Cin256_验证说明_2026-11-19.md) | [p6_c6_3x3_c256](D:/resnetcnn/experiments/p6_c6_3x3_c256) | [打开](D:/resnetcnn/experiments/p6_c6_3x3_c256/ResNet18_FPGA_P6_C6_3x3S2_Cin256_验证说明_2026-11-19.md) |
| P7-A | [ResNet18_FPGA_P7_A_真实残差块验证_2026-11-19.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_A_真实残差块验证_2026-11-19.md) | [p7a_residual](D:/resnetcnn/experiments/p7a_residual) | [打开](D:/resnetcnn/experiments/p7a_residual/doc/ResNet18_FPGA_P7_A_真实残差块验证_2026-11-19.md) |
| P7-B | [ResNet18_FPGA_P7_B_layer2_downsample_验证说明_2026-11-19.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_B_layer2_downsample_验证说明_2026-11-19.md) | [p7b_downsample](D:/resnetcnn/experiments/p7b_downsample) | [打开](D:/resnetcnn/experiments/p7b_downsample/doc/ResNet18_FPGA_P7_B_layer2_downsample_验证说明_2026-11-19.md) |
| P7-C | [ResNet18_FPGA_P7_C_两残差块串联验证.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_C_两残差块串联验证.md) | [p7c_layer1_chain](D:/resnetcnn/experiments/p7c_layer1_chain) | [打开](D:/resnetcnn/experiments/p7c_layer1_chain/doc/ResNet18_FPGA_P7_C_两残差块串联验证.md) |
| P7-C | [ResNet18_FPGA_P7_C_三残差块串联验证.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_C_三残差块串联验证.md) | [p7c_layer2_chain](D:/resnetcnn/experiments/p7c_layer2_chain) | [打开](D:/resnetcnn/experiments/p7c_layer2_chain/doc/ResNet18_FPGA_P7_C_三残差块串联验证.md) |
| P7-D | [ResNet18_FPGA_P7_D_整网定点参考与layer2_1验证.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_D_整网定点参考与layer2_1验证.md) | [p7d_network](D:/resnetcnn/experiments/p7d_network) | [打开](D:/resnetcnn/experiments/p7d_network/doc/ResNet18_FPGA_P7_D_整网定点参考与layer2_1验证.md) |
| P7-E | [ResNet18_FPGA_P7_E_layer3_0残差块验证.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_E_layer3_0残差块验证.md) | [p7e_layer3_0](D:/resnetcnn/experiments/p7e_layer3_0) | [打开](D:/resnetcnn/experiments/p7e_layer3_0/doc/ResNet18_FPGA_P7_E_layer3_0残差块验证.md) |
| P7-F | [ResNet18_FPGA_P7_F_layer3_1残差块验证.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_F_layer3_1残差块验证.md) | [p7f_layer3_1](D:/resnetcnn/experiments/p7f_layer3_1) | [打开](D:/resnetcnn/experiments/p7f_layer3_1/doc/ResNet18_FPGA_P7_F_layer3_1残差块验证.md) |
| P7-G | [ResNet18_FPGA_P7_G_layer4_0.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_G_layer4_0.md) | [p7g_layer4_0](D:/resnetcnn/experiments/p7g_layer4_0) | [打开](D:/resnetcnn/experiments/p7g_layer4_0/doc/ResNet18_FPGA_P7_G_layer4_0.md) |
| P7-H | [ResNet18_FPGA_P7_H_layer4_1.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_H_layer4_1.md) | [p7h_layer4_1](D:/resnetcnn/experiments/p7h_layer4_1) | [打开](D:/resnetcnn/experiments/p7h_layer4_1/doc/ResNet18_FPGA_P7_H_layer4_1.md) |
| P7-I | [ResNet18_FPGA_P7_I_分类头.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_I_分类头.md) | [p7i_head](D:/resnetcnn/experiments/p7i_head) | [打开](D:/resnetcnn/experiments/p7i_head/doc/ResNet18_FPGA_P7_I_分类头.md) |
| P7-J | [ResNet18_FPGA_P7_J_stem.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_J_stem.md) | [p7j_stem](D:/resnetcnn/experiments/p7j_stem) | [打开](D:/resnetcnn/experiments/p7j_stem/doc/ResNet18_FPGA_P7_J_stem.md) |
| P7-K | [ResNet18_FPGA_P7_K_stem_layer1.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_K_stem_layer1.md) | [p7k_stem_layer1](D:/resnetcnn/experiments/p7k_stem_layer1) | [打开](D:/resnetcnn/experiments/p7k_stem_layer1/doc/ResNet18_FPGA_P7_K_stem_layer1.md) |
| P7-L | [ResNet18_FPGA_P7_L_layer2.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_L_layer2.md) | [p7l_layer2](D:/resnetcnn/experiments/p7l_layer2) | [打开](D:/resnetcnn/experiments/p7l_layer2/doc/ResNet18_FPGA_P7_L_layer2.md) |
| P7-M | [ResNet18_FPGA_P7_M_layer3.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_M_layer3.md) | [p7m_layer3](D:/resnetcnn/experiments/p7m_layer3) | [打开](D:/resnetcnn/experiments/p7m_layer3/doc/ResNet18_FPGA_P7_M_layer3.md) |
| P7-N | [ResNet18_FPGA_P7_N_layer4_head.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_N_layer4_head.md) | [p7n_layer4_head](D:/resnetcnn/experiments/p7n_layer4_head) | [打开](D:/resnetcnn/experiments/p7n_layer4_head/doc/ResNet18_FPGA_P7_N_layer4_head.md) |
| P7-O | [ResNet18_FPGA_P7_O_full_network.md](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/doc/ResNet18_FPGA_P7_O_full_network.md) | [p7o_full_network](D:/resnetcnn/experiments/p7o_full_network) | [打开](D:/resnetcnn/experiments/p7o_full_network/doc/ResNet18_FPGA_P7_O_full_network.md) |

P7-O 原始运行记录还包括 [simulate.log](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P7_O_2026-12-03_103036/simulate.log)、[summary.txt](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P7_O_2026-12-03_103036/summary.txt) 和 [p7o_logits_dut.txt](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P7_O_2026-12-03_103036/p7o_logits_dut.txt)。P7-N 是后半网，P7-O 才是整网。

## 8. 论文取数与本地备份清单

### 整网周期统一用 stem_start_to_last_logit

| 版本 | 周期（拍） | 引用原表 |
|---|---:|---|
| P8-B | 536,349,542 | [B/C 整网](D:/resnetcnn/experiment-archive/P8/BC/P7-O/p8bc_p7o_cycles.csv) · [归档原表](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/BC/P7-O/p8bc_p7o_cycles.csv) |
| P8-C | 522,193,766 | [C/D 整网](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8cd-p7o/p8cd_p7o_cycles.csv) · [远端原表](https://github.com/magictrees25/fpga-accelerator/blob/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/p8cd-p7o/p8cd_p7o_cycles.csv) |
| P8-D | 508,050,278 | [C/D 整网](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8cd-p7o/p8cd_p7o_cycles.csv) · [远端原表](https://github.com/magictrees25/fpga-accelerator/blob/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/p8cd-p7o/p8cd_p7o_cycles.csv) |
| P8-E / E_native | 498,613,094 | [D/E 整网](C:/Users/Admin/.codex/worktrees/P9B/fpga-accelerator/reports/p8de-p7o/p8de_p7o_cycles.csv) · [远端原表](https://github.com/magictrees25/fpga-accelerator/blob/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/p8de-p7o/p8de_p7o_cycles.csv) |
| F_AA | 498,663,274 | [F3 对照表](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f3.pi7A8E/network_comparison.csv) · [远端原表](https://github.com/magictrees25/fpga-accelerator/blob/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02/reports/p8f_followup/f3.pi7A8E/network_comparison.csv) |
| F_CC | 451,477,354 | [F3 对照表](D:/resnetcnn/experiments/p8f_tile/P8F/reports/p8f_followup/f3.pi7A8E/network_comparison.csv) · [远端原表](https://github.com/magictrees25/fpga-accelerator/blob/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02/reports/p8f_followup/f3.pi7A8E/network_comparison.csv) |

- **同条件消融**　F_AA → F_CC 减少 47,185,920 拍，下降 9.4625%。**跨版本比较**　历史 P8-E → F_CC 减少 47,135,740 拍，下降 9.4534%。两条基线相差 50,180 拍。这里记录的都是整网仿真周期。
- **器件与计时**　P8-C、P8-E 的单 Tile OOC 用 `xc7a100tcsg324-1`，P8-F 和 G6b 用 `xc7z020clg484-1`。注明器件、时钟约束、统计区间、仿真或实板。单 Tile、整层、整网分别取表。
- **写作资料**　[EI 论文框架与补实验方案](D:/resnetcnn/deliverables/P8E_P8F_ResNet18_EI会议小论文框架与补实验方案.md) · [文献调研交接](D:/resnetcnn/ResNet18_残差块优化_文献调研交接.md) · [设计说明](D:/resnetcnn/deliverables/resnet18_design/ResNet18_FPGA_加速器设计说明.md)。实验数字回到上面的报告和原表核对。

### 本地原件、归档副本和保留范围

`experiment-archive` 的 [manifest.csv](D:/resnetcnn/experiment-archive/manifest.csv) 列出 **104 份资料**，包括 29 份原始 CSV、57 份通过验证的日志、9 份实现报告、5 份研究与上板报告、4 份 JSON。归档提交共有 107 个文件，另 3 个为 README、清单本身及 Git 属性文件。

原工作树中的文件即使仍显示 `??`，也可能已在归档分支保存。核对原件用 `source_sha256`，核对归档副本用 `archive_sha256`。29 份 CSV 原样保存。部分日志、报告为统一编码、隐藏本机信息或修正链接而调整过，两个校验值可能不同。

| 本机原件 | 当前归档状态 |
|---|---|
| [P8G5 综合报告](D:/resnetcnn/experiments/p8g_tile/P8G5/reports/P8G_实验报告.md) | [G1～G5 综合报告](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/G/P8G_%E5%AE%9E%E9%AA%8C%E6%8A%A5%E5%91%8A.md) 已上传，引用时可与 [归档日志](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/P8/G/G5_conv1_full/sim.log) 和 [G5 原表](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_layer31_conv1_full_cycles.csv) 配对。 |
| [P8-F conv1 整层目录](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reports/P8F/p8f_layer31_full) | [512 行逐 Tile 表](D:/resnetcnn/experiment-archive/P8/F/conv1_full/p8f_layer31_conv1_full.csv)、[周期表](D:/resnetcnn/experiment-archive/P8/F/conv1_full/p8f_layer31_conv1_full_cycles.csv) 和 [仿真日志](D:/resnetcnn/experiment-archive/P8/F/conv1_full/sim.log) 已归档。 |
| [原始 XSim 输出](D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/fpga_ai_accelerator/fpga_ai_accelerator.sim)、[F 的 verification_results](D:/resnetcnn/experiments/p8f_tile/P8F/verification_results)、[F 八 Tile](D:/resnetcnn/experiments/p8f_8tiles) | [F 单 Tile](D:/resnetcnn/experiment-archive/P8/F/conv1_tile) 和 [F 八 Tile](D:/resnetcnn/experiment-archive/P8/F/conv1_8tiles) 已归档。G1 用 [13:20:39 通过记录](https://github.com/magictrees25/fpga-accelerator/blob/7cf1e279c7f19c7a38b0778a3dcc24ddfc6f0596/reports/p8g1_layer31_tile/20261229_132039/README.md)，13:20:23 中止运行的残缺 CSV 已排除。 |
| [P9A](D:/resnetcnn/output/P9A_SmartSL)、[P9B](D:/resnetcnn/output/P9B_SmartSL)、[P9C](D:/resnetcnn/output/P9C_SmartSL)、[P9D](D:/resnetcnn/output/P9D_SmartSL) 实板目录 | [P9 验证资料](D:/resnetcnn/experiment-archive/P9)已收录有效 JTAG 日志和读回表，B～D 另有实现报告。BIT、ELF、XSA 和 Vivado 生成工程保留在本机。 |
| [本索引所在目录](D:/resnetcnn) | 本索引、论文草稿、实验方案与预检脚本按本地资料管理。旧版《远端未收录实验文件清单》记录的是归档前状态，查本次上传范围以 [归档清单](https://github.com/magictrees25/fpga-accelerator/blob/d3a3eac589eae05689bb9a2043e0f9d0ed560af9/manifest.csv) 为准。 |

### 下次换目录时如何复查

下面的 PowerShell 命令只读取仓库状态。把第一行路径改成任一已列出的工作树，就能检查那个目录。

```powershell
$repo = 'D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main'
git -C $repo worktree list
git -C $repo status --short --branch
git -C $repo log -1 --oneline
git -C $repo ls-remote --heads --tags origin
```

此次更新核对了本机工作树、GitHub 远端分支与归档文件校验值。未重新运行仿真、综合或上板。后续补实验时，建议同时记录实验名、运行版本、原始数据路径、统计区间与归档提交号。
