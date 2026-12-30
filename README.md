# ResNet-18 FPGA 加速器实验归档

本分支收录截至 2026-12-30 从开发目录补存的 **104 份实验资料**，其中有 29 份原始 CSV、57 份通过验证的日志、9 份布线和时序等实现报告、5 份研究与上板报告、4 份 JSON。每份文件的路径、类型和校验值见 [manifest.csv](manifest.csv)。

**论文常用入口**　[P8-F 整层周期](P8/F/conv1_full/p8f_layer31_conv1_full_cycles.csv) · [P8-G1～G5 综合报告](P8/G/P8G_实验报告.md) · [P9D 整层实板日志](P9/D/board/jtag_p9d_full_20261227_203018_666.log) · [上板实验汇报](P9/reports/12.28_Zynq_ResNet18上板实验汇报.docx)

本分支独立存放实验资料。表格右栏链接到开发分支的固定提交，方便从已有记录查回源码与其他结果。提交号标识资料所在的版本，具体运行版本以各实验原表和日志为准。

## 1. 早期验证和整网基线

| 阶段 | 本次归档 | 相关版本与记录 |
|---|---|---|
| 原始工程复现 | [复现评估](Baseline/upstream/fpga_ai_accelerator_复现与评估.md) · [10 组回归](Baseline/upstream/results) · [3 组卷积](Baseline/upstream/conv_results) | 两份 summary.json 中所有用例的 strict_pass 均为 true，期望数量与实际匹配数量相等。 |
| Baseline V1 | [392 个 Tile 原表](Baseline/layer1/layer1_baseline_tiles.csv) · [周期汇总](Baseline/layer1/layer1_baseline_summary.csv) · [周期分析](Baseline/layer1/Baseline_V1_逐周期数据流与K并行方案.md) | [早期代码](https://github.com/magictrees25/fpga-accelerator/tree/712ad35158a0656e6e1be99369eb0b6630eb5053)。文中的候选并行方案和静态检查仅用于分析。 |
| P2 | [原版](P2/original) · [地址优化](P2/addr_opt) | 每版分别验证 1、8、392 个 Tile。[P2 早期实现报告](https://github.com/magictrees25/fpga-accelerator/tree/1b44c69d9fed77f221c65236b46a455d132e48fd/reports) |
| P3～P6 | 已在开发分支保存，沿用此前记录 | [P3](https://github.com/magictrees25/fpga-accelerator/tree/6b342c580a7b7ac33da520b9fc6ff158177a237d/reports/P3) · [P4 源码](https://github.com/magictrees25/fpga-accelerator/tree/b11848898a1e6e29778219785b2a658f3f796f8a) · [P5 实现报告](https://github.com/magictrees25/fpga-accelerator/tree/f5833020023d7bfb5b37e26058cf935078462424/reports) · [P6 至 P7-B 总结](https://github.com/magictrees25/fpga-accelerator/blob/7d1e419d842a3f0e1657e89775fc8b8894ca34a7/doc/ResNet18_FPGA_P6%E8%87%B3P7B_%E9%98%B6%E6%AE%B5%E8%BF%9B%E5%BA%A6%E6%80%BB%E7%BB%93_2026-11-19.md) |
| P7-O | [整网仿真日志](P7/P7-O/simulate.log) | [整网验证说明](https://github.com/magictrees25/fpga-accelerator/blob/7d1e419d842a3f0e1657e89775fc8b8894ca34a7/doc/ResNet18_FPGA_P7_O_full_network.md) |

## 2. P8 卷积调度优化与对照

| 阶段 | 归档内容 | 已有报告或数据 |
|---|---|---|
| A / B | [A、B 同轮对照](P8/AB/layer4) · [B 单独验证](P8/B/layer4) | [周期对照](https://github.com/magictrees25/fpga-accelerator/blob/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/P8AB_layer4_full_20261207_152933_27396/cycle_summary.csv) |
| C · layer4.0.conv2 | [单 Tile](P8/C/conv2_tile) · [8 Tile](P8/C/conv2_8tiles) · [整层](P8/C/conv2_full) · [残差块](P8/C/block) | [P8-C 单层记录](https://github.com/magictrees25/fpga-accelerator/blob/9b7d855b33417a0c176d24fa90c7f628eddb218e/doc/ResNet18_FPGA_P8_C_layer4_0_conv2_reuse4.md) |
| B / C | [P7-N 后半网](P8/BC/P7-N) · [P7-O 整网](P8/BC/P7-O) | 两次对照分别核对 1,000 个有符号 INT32 输出，B、C 均与各自参考逐项相同。 |
| D · layer4.1.conv1 | [单 Tile](P8/D/conv1_tile) · [8 Tile](P8/D/conv1_8tiles) · [整层](P8/D/conv1_full) · [残差块](P8/D/block) | [P8-B/C/D 总结](https://github.com/magictrees25/fpga-accelerator/blob/d849aa050abd91861474fb539b606e82505bfc82/doc/P8%20%E5%9B%9B%E4%BD%8D%E7%BD%AE%E6%9D%83%E9%87%8D%E5%A4%8D%E7%94%A8%E6%95%B4%E7%BD%91%E5%AE%9E%E9%AA%8C%E6%80%BB%E7%BB%93.md) |
| C / D | [后半网日志](P8/CD/P7-N/sim.log) · [整网日志](P8/CD/P7-O/sim.log) | [后半网表](https://github.com/magictrees25/fpga-accelerator/tree/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/P8CD_P7N_VCS_20261216) · [整网表](https://github.com/magictrees25/fpga-accelerator/tree/9b7d855b33417a0c176d24fa90c7f628eddb218e/reports/p8cd-p7o) |
| E · layer4.1.conv1 | [8 Tile](P8/E/conv1_8tiles) · [整层](P8/E/conv1_full) · [残差块](P8/E/block) | [P8-E 总结](https://github.com/magictrees25/fpga-accelerator/blob/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/P8E/P8E%E5%AE%9E%E9%AA%8C%E6%80%BB%E7%BB%93.md) |
| D / E | [后半网日志](P8/DE/P7-N/sim.log) · [整网日志](P8/DE/P7-O/sim.log) | [后半网表](https://github.com/magictrees25/fpga-accelerator/tree/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/p8de_p7n) · [整网表](https://github.com/magictrees25/fpga-accelerator/tree/e228e9e1db4018132a1e740466353fa68ea8be6a/reports/p8de-p7o) |
| F · layer3.1.conv1 | [单 Tile](P8/F/conv1_tile) · [8 Tile](P8/F/conv1_8tiles) · [整层](P8/F/conv1_full) | [P8-F 前期报告](https://github.com/magictrees25/fpga-accelerator/blob/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02/reports/P8F_%E5%AE%9E%E9%AA%8C%E8%BF%9B%E5%BA%A6.md) |
| F · layer3.1 残差块 | [A/A、B/A、C/A](P8/F/block_AA_BA_CA) · [conv2 八 Tile](P8/F/conv2_8tiles) · [C/A、C/B、C/C](P8/F/block_CA_CB_CC) | [F1～F3 最终报告](https://github.com/magictrees25/fpga-accelerator/blob/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02/reports/P8F_F1-F3_%E5%AE%9E%E6%B5%8B%E4%B8%8E%E6%95%B4%E7%BD%91%E5%8A%A0%E9%80%9F.md) · [整网原表](https://github.com/magictrees25/fpga-accelerator/blob/b9ffd09bb12a15dd9e23ce67cd272a8a919b8b02/reports/p8f_followup/f3.pi7A8E/network_comparison.csv) |
| G1～G5 · 1×4 / 2×2 | [综合报告](P8/G/P8G_实验报告.md) · [G5 整层 VCS 日志](P8/G/G5_conv1_full/sim.log) | [G5 周期表](https://github.com/magictrees25/fpga-accelerator/blob/de7ebc4bd1b0df4c730011d4c6752e8f7541c29f/reports/p8g5/p8g5-layer31-full.T7MF9r/p8g5_layer31_conv1_full_cycles.csv) |
| G6～G9 | 已在开发分支保存 | [G6b 同 RTL 资源对照](https://github.com/magictrees25/fpga-accelerator/blob/f221b369afd09c575d941c07e8ddc96fde2f940d/reports/p8g6_layer31_ooc_20261229_233551_183/comparison.csv) · [G6～G9 综合报告](https://github.com/magictrees25/fpga-accelerator/blob/7b89ce45cab56684714ddeefe30b617928a2575a/reports/P8G6_G7_G8_G9_%E5%AE%9E%E9%AA%8C%E6%8A%A5%E5%91%8A.md) |

### P8-F 整层原表复核

[逐 Tile 表](P8/F/conv1_full/p8f_layer31_conv1_full.csv) 的 512 行按列求和，与[周期汇总](P8/F/conv1_full/p8f_layer31_conv1_full_cycles.csv)中 `sum_start_to_done` 一致。A 为逐位置装载，B 为四位置权重复用，C 再复用激活窗口。

| layer3.1.conv1 计时范围 | A（拍） | B（拍） | C（拍） |
|---|---:|---:|---:|
| 512 个 Tile 的启动至完成周期之和 | 47,825,408 | 33,669,632 | 24,232,448 |
| 首次启动至最后读回 | 47,902,187 | 33,746,411 | 24,309,227 |

G5 比较整层形状，G6b 比较同一 RTL 的硬件代价，G7～G9 仅验证右下角单 Tile 的无效组跳过。使用各自计时范围和对照条件。

## 3. P9 Smart SL 板级验证

[PS/PL 集成阶段报告](P9/reports/Zynq_ResNet18系统集成汇报.docx)记录早期设计与联调。[12 月 28 日上板报告](P9/reports/12.28_Zynq_ResNet18上板实验汇报.docx)记录实板结果。**P9D 验证范围为 layer4.0.conv2 整层**，P8 的整网数据来自仿真。

| 阶段 | 板上验证 | 配套记录 |
|---|---|---|
| P9A | [单 Tile，两次通过日志与 128 行读回](P9/A/board) | [单 Tile 代码](https://github.com/magictrees25/fpga-accelerator/tree/b88a7a9a9c664b680d72d43af97c01e0dd75bc26/ps/smart_sl) |
| P9B | [8 Tile 正常与第二 Tile 超时](P9/B/board) | [实现报告](P9/B/implementation) · [P9B 代码](https://github.com/magictrees25/fpga-accelerator/tree/ea111ca2f51e181c83cc7b5e89aa9ece38f5d65e/ps/smart_sl) |
| P9C | [DDR 单 Tile 两组输入，256 行](P9/C/board) | [AXI 仿真](P9/C/axi_sim) · [实现报告](P9/C/implementation) · [P9C 快照](https://github.com/magictrees25/fpga-accelerator/blob/b5b42eb8c3a38d6c4bc81f294cefffe1836cec82/ps/smart_sl/p9c/README.md) |
| P9D | [8 Tile 冒烟测试](P9/D/board/outputs_smoke.csv) · [256 Tile 整层](P9/D/board/outputs_full.csv) | [AXI 仿真](P9/D/axi_sim) · [实现报告](P9/D/implementation) · [P9D 说明](https://github.com/magictrees25/fpga-accelerator/blob/612058c8249a56e13c95ea57497a4a3334393c5b/ps/smart_sl/p9d/README.md) |

- P9B 的 [timeout PASS](P9/B/board/jtag_timeout_20261227_150041_503.log) 是预期的异常处理测试。第二个 Tile 轮询 32 次后退出，未读取该 Tile 的结果。
- P9D 整层与冒烟测试的实板 CSV 分别含 25,088 和 784 个有效输出。每行实际值与期望值一致，实板和 AXI 仿真两份数据也逐行相同。两种来源分别保存在 `board` 和 `axi_sim`。
- B、C、D 的布线报告均记录 0 个布线错误，时序报告均显示满足所设约束。

## 4. 归档说明

- 本次核对已有结果，未重新运行仿真或上板。只收录有明确通过记录的运行，排除了中止运行、空表、仅含表头的 CSV、编译过程、生成工程和构建产物。未执行的方案和论文草稿保留在本机。
- 所有原始实验 CSV 按字节保存。清单中 `data_rows` 不含表头，`source_sha256` 对应本地原件，`archive_sha256` 对应归档副本。清单本身、此说明及 Git 属性文件不计入 104 份实验资料。
- 文本副本统一使用 UTF-8，环境路径前缀和主机名以 PROJECT、WORKSPACE、VCS_ROOT、BUILD_HOST 代替。报告内部链接按归档位置或固定版本调整。Word 副本清除了作者和最后修改者字段，正文与媒体未改动。
