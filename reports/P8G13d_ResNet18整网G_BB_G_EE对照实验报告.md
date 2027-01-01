# P8-G13d ResNet18 整网 G_BB 与 G_EE 对照实验报告

## 1. 实测结论

**两组整网仿真均通过。G_EE 比 G_BB 少用 10,897,920 拍，整网周期下降 2.425100%，加速比为 1.024854×。** 两组各完成 10,896 个 Tile，8 处真实数据交接和 1,000 个有符号 INT32 分类值全部通过复核。

本轮只切换了 `layer3.1` 的两个卷积层。该块在 G_BB 中占整网周期的 10.352331%，切换到 G_EE 后，块内周期下降 23.425643%。两者相乘得到整网降幅 2.425100%。从首次启动到最后一组分类值接收，节省的拍数与块内节省的拍数完全相等。

相对 P8-F F3 的历史 F_CC，G_EE 共节省 12,995,072 拍，整网周期下降 2.878344%。其中 2,097,152 拍来自 1×4 改为 2×2 联合复用，另有 10,897,920 拍来自空组全流程跳过及相应的尾部读回减少。

## 2. 实验配置和计时范围

本轮基于 P8G13c 的 `878205a`，两组运行记录均标记为 `878205a+P8G13d`。Linux VCS L-2016.06_Full64，仿真时钟周期 10 ns，使用 P7-J 至 P7-N 的第 0 帧数据。两组共用 [G9 RTL](../rtl/fpga_system_top_p8g9_layer31_shape_tile.sv)、[整网测试平台](../tb/tb_p8g13d_p7o_full_network.sv)和 [layer3.1 数据交接逻辑](../tb/p8g13d_layer31_chain.sv)。

| 组别 | 数据来源 | layer3.1 的 conv1 / conv2 | 空组跳过开关（装载、计算、输出） |
| --- | --- | --- | --- |
| F_CC | P8-F F3 历史实测 | 1×4 联合复用 / 1×4 联合复用 | 保留空组流程 |
| G_BB | 本轮 VCS 实测 | 2×2 联合复用 / 2×2 联合复用 | 000 / 000 |
| G_EE | 本轮 VCS 实测 | 2×2 联合复用 / 2×2 联合复用 | 111 / 111 |

G_BB 和 G_EE 均启用激活复用和尾部中心掩码。每组的 conv1 和 conv2 分别在开头复位一次，各连续执行 512 个 Tile。两组使用相同的前段和尾段，保留分类头 D/E 双路径校验。

整网计时从 Stem 首次接受启动到尾段 E 路径第 125 组分类值完成握手。块内计时从 conv1 首次接受启动到 conv2 最后一次正式读请求。周期按两个事件的时间差除以 10 ns 计算。报告中的周期反映这一帧的 RTL 仿真结果，服务器运行时间和上板时序需分别衡量。

## 3. 功能与数据交接

| 每组核对项目 | G_BB | G_EE |
| --- | ---: | ---: |
| 整网 Tile 数 | 10,896 | 10,896 |
| layer3.1 Tile 数 | 1,024 | 1,024 |
| 整网交接次数 | 8 | 8 |
| 交接的 INT8 值总数 | 752,640 | 752,640 |
| layer3.1 输入 X、conv1 读回 M、conv2 输入、块输出 Y | 各 50,176 | 各 50,176 |
| 分类值与第 0 帧参考逐项匹配 | 1,000 / 1,000 | 1,000 / 1,000 |
| 重复、遗漏、未知值、数值错误 | 0 | 0 |

逐项核对了两组的交接数据、M、Y 和分类值，均与 F_CC 历史数据一致。按 HWC 地址还原本轮实际读回后，M 和 Y 分别与 [P7-M 输出文件](../reference/p7m_layer3/layer3_1/output.mem)的前、后 50,176 项一致。每组的 conv2 激活写入均与同组的 M 一致，后处理的有效捷径输入均与本次 layer3.0 交接的 X 一致。X 中有 22,213 个非零值，加入捷径后有 13,737 个位置的输出相对仅执行主支及 ReLU 时发生变化。

两组的 Top-5 类别及其分类值均为 258（32,453）、279（26,301）、270（26,086）、259（22,493）、257（21,858）。分类值逐项匹配 [P7-N 第 0 帧参考](../reference/p7n_layer4_head/head/logits.mem)。

### 交接时间戳

下表取自两份 `sim.log` 中的 `edges_ns` 记录。时间以 ns 计，差值按 G_BB 减 G_EE 换算为拍。

| 事件 | G_BB 时间（ns） | G_EE 时间（ns） | 提前（拍） |
| --- | ---: | ---: | ---: |
| Stem 首次启动 | 14,775 | 14,775 | 0 |
| layer3.0 首次启动 | 1,951,658,645 | 1,951,658,645 | 0 |
| layer3.0 最后读请求 | 2,700,499,395 | 2,700,499,395 | 0 |
| layer3.1 首次启动 | 2,700,499,645 | 2,700,499,645 | 0 |
| layer3.1 最后读请求 | 3,165,712,915 | 3,056,733,715 | 10,897,920 |
| layer4.0 首次启动 | 3,165,713,165 | 3,056,733,965 | 10,897,920 |
| 最后一组分类值接收 | 4,493,816,795 | 4,384,837,595 | 10,897,920 |

两组的 layer3.0 → layer3.1、conv1 → conv2、layer3.1 → layer4.0 三处交接均为 250 ns，即 25 拍。整网 8 处交接间隔按执行顺序均为 6,985、25、25、25、25、25、25、7 拍。前 5 处交接的时间戳相同，后 3 处均提前 10,897,920 拍。layer4.0 启动至最后分类值接收在两组中均为 132,810,363 拍。

## 4. 周期实测

| 组别 | conv1（拍） | conv2（拍） | layer3.1 含交接（拍） | 整网（拍） |
| --- | ---: | ---: | ---: | ---: |
| F_CC（历史） | 24,309,227 | 24,309,227 | 48,618,479 | 451,477,354 |
| G_BB（本轮） | 23,260,651 | 23,260,651 | 46,521,327 | 449,380,202 |
| G_EE（本轮） | 17,811,691 | 17,811,691 | 35,623,407 | 438,482,282 |

| 整网对照 | 节省（拍） | 周期降幅 | 加速比 |
| --- | ---: | ---: | ---: |
| F_CC → G_BB | 2,097,152 | 0.464509% | 1.004667× |
| G_BB → G_EE | 10,897,920 | 2.425100% | 1.024854× |
| F_CC → G_EE | 12,995,072 | 2.878344% | 1.029636× |

三条路径的整网周期扣除 layer3.1 后均为 402,858,875 拍。按仿真时钟换算，G_BB 与 G_EE 分别为 4.49380202 s 和 4.38482282 s，单帧相差 108.9792 ms。

## 5. 周期收益归因

### 1×4 改为 2×2 联合复用

将历史 F_CC 与本轮 G_BB 按卷积层、空间起点和输出通道起点逐个配对。1,024 个 Tile 均从 18,432 次激活字节写入降到 16,384 次，每个 Tile 少写 2,048 字节，启动到完成及启动到最后读请求均少 2,048 拍。权重写入次数与尾部读回次数逐个相同。两层合计节省 1,024 × 2,048 = 2,097,152 拍。

### 2×2 空组全流程跳过

按相同地址逐个配对 G_BB 和 G_EE。下表按每层统计，conv1 和 conv2 的结果相同。单 Tile 节省包含从启动到最后读请求的全部周期。

| 区域 | 每层 Tile 数 | G_BB 启动到完成（拍） | G_EE 启动到完成（拍） | 每 Tile 少读尾部值 | 每 Tile 节省（拍） | 两层合计节省（拍） |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 完整区域 | 288 | 45,281 | 45,281 | 0 | 0 | 0 |
| 右边界 | 96 | 45,281 | 22,641 | 64 | 22,704 | 4,359,168 |
| 下边界 | 96 | 45,281 | 22,641 | 64 | 22,704 | 4,359,168 |
| 右下角 | 32 | 45,281 | 11,321 | 96 | 34,056 | 2,179,584 |
| 合计 | 512 | | | | | 10,897,920 |

两层合计 576 个完整区域 Tile 的启动到完成、启动到最后读请求、相邻 Tile 间隔均逐项相同。每层 2,048 个空间组中有 480 个空组，G_EE 全部跳过。对这 960 个空组逐行检查，装载、激活和权重写入、计算、后处理、写回、读请求、BRAM 读取和响应计数均为零。每层出现 32 个旧数据字，旧数据命中为零。

| 两层合计 | G_BB（拍） | G_EE（拍） | 节省（拍） |
| --- | ---: | ---: | ---: |
| LOAD | 26,346,496 | 20,171,776 | 6,174,720 |
| START_K | 65,536 | 50,176 | 15,360 |
| WAIT_K | 19,857,408 | 15,203,328 | 4,654,080 |
| SEND_POST | 16,384 | 12,544 | 3,840 |
| WAIT_POST | 81,920 | 62,720 | 19,200 |
| 启动到完成小计 | 46,367,744 | 35,500,544 | 10,867,200 |
| 完成到最后读请求 | 132,096 | 101,376 | 30,720 |
| Tile 间隔 | 21,462 | 21,462 | 0 |
| conv1 → conv2 交接 | 25 | 25 | 0 |
| layer3.1 合计 | 46,521,327 | 35,623,407 | 10,897,920 |

每跳过一个空组，启动到完成少 11,320 拍，同时少读 32 个尾部值。两层合计 960 × (11,320 + 32) = 10,897,920 拍。每层仍有 50,176 个有效读回，两层的 30,720 次尾部读回全部省去。每层的 511 个 Tile 间隔均为 21 拍。

## 6. 预测与实测复核

预检用历史 F_CC 的整网周期扣除其 layer3.1 周期，再加上 G13c 对应配置的块周期。G13c 使用 P7-F 单块数据，本轮使用整网实际交接的 P7-M 数据。两组均以本次 VCS 时间戳和计数记录作为实测依据。

| 组别 | 预检预测整网（拍） | VCS 实测整网（拍） | 实测减预测（拍） |
| --- | ---: | ---: | ---: |
| G_BB | 449,380,202 | 449,380,202 | 0 |
| G_EE | 438,482,282 | 438,482,282 | 0 |

两组的 conv1、conv2 和整块周期也分别与预测一致。两次 VCS 运行均返回 0。每组编译日志均有 64 条 `TFIPC` 告警，来自旧 Stem 阵列 `systolic_array.sv` 中 `mac_unit` 的 `clear_pipe` 端口悬空，与 [F3 记录](P8F_F1-F3_实测与整网加速.md)一致。两组均通过功能和计时检查。

在 P8G13d 工作树根目录重新运行以下命令，输出与服务器的 `comparison.log` 逐行一致，最终标志为 `PASS: P8-G13d VCS network audit G_BB G_EE`。

```powershell
python -B verification/check_p8g13d_network.py --results reports/p18g13d/p8g13d-network.wtrrtD
```

## 7. 原始证据

- [预检预测](p18g13d/p8g13d-network.wtrrtD/preflight.log) · [服务器复核日志](p18g13d/p8g13d-network.wtrrtD/comparison.log) · [整网对照 CSV](p18g13d/p8g13d-network.wtrrtD/network_comparison.csv) · [Python 复核脚本](../verification/check_p8g13d_network.py)
- [G13c 单块实测报告](P8G13c_layer3.1_完整残差块连续验证实验报告.md) · [F_CC 历史周期](p8f_followup/f3.pi7A8E/net_cc/cycles.csv) · [F_CC Tile 明细](p8f_followup/f3.pi7A8E/net_cc/tiles.csv) · [F_CC 分类值](p8f_followup/f3.pi7A8E/net_cc/logits.csv)
- [VCS 运行脚本](../verification/run_p8g13d_vcs.sh) · [编译清单](../verification/p8g13d_network.f)

| 原始记录 | G_BB | G_EE |
| --- | --- | --- |
| 运行配置和日志 | [配置](p18g13d/p8g13d-network.wtrrtD/net_bb/run_info.txt) · [编译](p18g13d/p8g13d-network.wtrrtD/net_bb/compile.log) · [仿真](p18g13d/p8g13d-network.wtrrtD/net_bb/sim.log) · [复核](p18g13d/p8g13d-network.wtrrtD/net_bb/check_results.txt) | [配置](p18g13d/p8g13d-network.wtrrtD/net_ee/run_info.txt) · [编译](p18g13d/p8g13d-network.wtrrtD/net_ee/compile.log) · [仿真](p18g13d/p8g13d-network.wtrrtD/net_ee/sim.log) · [复核](p18g13d/p8g13d-network.wtrrtD/net_ee/check_results.txt) |
| 整网周期和交接 | [周期](p18g13d/p8g13d-network.wtrrtD/net_bb/cycles.csv) · [边界](p18g13d/p8g13d-network.wtrrtD/net_bb/boundaries.csv) · [HWC](p18g13d/p8g13d-network.wtrrtD/net_bb/handoffs_hwc.mem) · [分类值](p18g13d/p8g13d-network.wtrrtD/net_bb/logits.csv) | [周期](p18g13d/p8g13d-network.wtrrtD/net_ee/cycles.csv) · [边界](p18g13d/p8g13d-network.wtrrtD/net_ee/boundaries.csv) · [HWC](p18g13d/p8g13d-network.wtrrtD/net_ee/handoffs_hwc.mem) · [分类值](p18g13d/p8g13d-network.wtrrtD/net_ee/logits.csv) |
| 块内计时和交接 | [计时](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_block_cycles.csv) · [交接](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_handoff.csv) · [后处理输入](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv2_post_inputs.csv) | [计时](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_block_cycles.csv) · [交接](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_handoff.csv) · [后处理输入](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv2_post_inputs.csv) |
| conv1 | [层周期](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv1_layer_cycles.csv) · [Tile](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv1_tile_perf.csv) · [空间组](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv1_groups.csv) · [计算段](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv1_segments.csv) · [读回](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv1_readback.csv) · [HWC](p18g13d/p8g13d-network.wtrrtD/net_bb/conv1_hwc.mem) | [层周期](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv1_layer_cycles.csv) · [Tile](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv1_tile_perf.csv) · [空间组](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv1_groups.csv) · [计算段](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv1_segments.csv) · [读回](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv1_readback.csv) · [HWC](p18g13d/p8g13d-network.wtrrtD/net_ee/conv1_hwc.mem) |
| conv2 | [层周期](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv2_layer_cycles.csv) · [Tile](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv2_tile_perf.csv) · [空间组](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv2_groups.csv) · [计算段](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv2_segments.csv) · [读回](p18g13d/p8g13d-network.wtrrtD/net_bb/p8g13d_conv2_readback.csv) · [HWC](p18g13d/p8g13d-network.wtrrtD/net_bb/conv2_hwc.mem) | [层周期](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv2_layer_cycles.csv) · [Tile](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv2_tile_perf.csv) · [空间组](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv2_groups.csv) · [计算段](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv2_segments.csv) · [读回](p18g13d/p8g13d-network.wtrrtD/net_ee/p8g13d_conv2_readback.csv) · [HWC](p18g13d/p8g13d-network.wtrrtD/net_ee/conv2_hwc.mem) |
