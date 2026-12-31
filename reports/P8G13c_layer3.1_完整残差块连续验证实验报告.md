# P8-G13c layer3.1 完整残差块连续验证实验报告

Linux VCS L-2016.06_Full64 · 2026-12-31 · 运行编号 `p8g13c-layer31-block.f3q4ar`

## 1. 实测结论

**B/B、E/E 两组共 2,048 次 Tile 验证全部通过。** 每组的 conv1、conv2 各在开头复位一次，连续完成 512 个 Tile。两组的中间值 M 和最终输出 Y 各有 50,176 个有效 HWC 地址，逐值一致，全部匹配 P7-F。

两组分别用本次 conv1 真实读回驱动 conv2。每组 50,176 个实际激活输入均与同组的 M 一致，层间交接均为 **25 拍**。两层各自的 288 个完整区域 Tile 均无周期回退。

从 conv1 首次接受启动到 conv2 最后一次正式读请求，B/B 为 46,521,327 拍，E/E 为 35,623,407 拍。**整块节省 10,897,920 拍，降幅 23.425643%，加速比 1.305920×**。实测与预检预测的差值为 0 拍。

## 2. 测试配置与数据路径

P8G13c 基于 P8G13b 的 `0bb3e3b`，保留 [G9 RTL](../rtl/fpga_system_top_p8g9_layer31_shape_tile.sv)。两层均采用 2×2 联合复用、激活复用和尾部中心掩码。B/B 两层的空组跳过开关均为 `000`，E/E 均为 `111`，三位分别控制装载、计算和输出。

输入和输出形状为 14×14×256，卷积核 3×3，步长 1，填充 1。物理 Tile 为 4×4×8，空间位置按行优先遍历，原点坐标取 0、4、8、12，每个位置依次处理 32 个输出通道组。仿真时钟周期为 10 ns。

- [完整残差块 Testbench](../tb/tb_p8g13c_layer31_block.sv) 复用 [G11 conv1 驱动](../tb/p8g11_layer31_tile_case.sv) 和 [G13b conv2 驱动](../tb/p8g13b_layer31_conv2_tile_case.sv)。启动每组前先将 conv2 输入置为未知值，按有效物理地址收集实际 conv1 读回。全部 M 到齐并排空末次读响应后才启动 conv2。
- 主支输入 M 来自同组 conv1，恒等捷径 X 取自 [P7-F 的原始块输入](../reference/p7f_layer3_1/input.mem)。conv2 的实际激活写入按窗口位置、分组、通道分块和物理地址还原 HWC，逐次比对 M。每个 HWC 的首次实际写入单独记录在 [交接表](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_handoff.csv)。
- [Python 预检和复核脚本](../verification/check_p8g13c_layer31_block.py) 从 X 和两套权重独立计算两层各 50,176 个位置的四段累加值、量化结果和残差输出。参考值用于校验。正式仿真包只传递 P7-F 向量目录和结果目录。

## 3. 交接与输出复核

[整块周期表](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_block_cycles.csv) 记录以下实际采样时刻，单位为 ns。交接从 conv1 末次正式读地址采样沿计至 conv2 首次启动采样沿。

| 配置 | conv1 首次启动 | conv1 末读 | conv2 首次启动 | conv2 末读 | 交接 |
|---|---:|---:|---:|---:|---:|
| B/B | 235 | 232,606,745 | 232,606,995 | 465,213,505 | 250 ns |
| E/E | 465,213,755 | 643,330,665 | 643,330,915 | 821,447,825 | 250 ns |

两组各自的 50,176 个 M 地址未出现重复、遗漏或数值差异。交接表共 100,352 行，逐行核对 conv1 的实际读回、conv2 激活输入和首次使用该值的 Tile。两组 M 和 Y 分别与 P7-F 逐项一致，B/B 每层另有 15,360 个尾部读回值通过检查，E/E 的尾部读回计数为零。

conv2 每组预装 8,192 个捷径字。根据后处理端口记录重新计算 Q24 舍入、残差相加和 ReLU，确认每组有 22,182 个非零捷径值，其中 13,728 个改变了最终输出。

## 4. 周期实测

每个 Tile 在 `done` 后第 2 拍首次正式读回。每层有 511 个块间间隔，各 21 拍。整块周期等于两层启动至完成之和、两层读回拍数、块间间隔和 25 拍层间交接之和。

| 计时项 | B/B | E/E | B/B 减 E/E |
|---|---:|---:|---:|
| conv1 启动至完成之和 | 23,183,872 | 17,750,272 | 5,433,600 |
| conv2 启动至完成之和 | 23,183,872 | 17,750,272 | 5,433,600 |
| 两层启动至完成之和 | 46,367,744 | 35,500,544 | 10,867,200 |
| 两层正式读回拍数 | 132,096 | 101,376 | 30,720 |
| 两层块间间隔 | 21,462 | 21,462 | 0 |
| 层间交接 | 25 | 25 | 0 |
| 整块首次启动至末读 | 46,521,327 | 35,623,407 | 10,897,920 |

两层启动至完成之和的降幅为 23.436982%，加速比为 1.306114×。计至末读的仿真时间分别为 465.21327 ms、356.23407 ms。VCS 对两组连续验证记录的 CPU 时间为 403.390 秒。

### 按区域核对

各行的 Tile 数为每层数量，周期为单 Tile 实测。两层各自的所有通道组均符合下表。

| 区域 | 每层 Tile 数 | B 完成 | E 完成 | 完成节省 | 计至末读节省 |
|---|---:|---:|---:|---:|---:|
| 完整区域 | 288 | 45,281 | 45,281 | 0 | 0 |
| 右边界 | 96 | 45,281 | 22,641 | 22,640 | 22,704 |
| 下边界 | 96 | 45,281 | 22,641 | 22,640 | 22,704 |
| 右下角 | 32 | 45,281 | 11,321 | 33,960 | 34,056 |

E/E 每层跳过 480 个空组，两层共 960 个。空组的装载、计算、后处理、写回、读请求、BRAM 读使能和读响应活动计数均为零。每层在 Tile 96、224、352、384、480 发生掩码收缩，保留的旧字数依次为 8、8、8、4、4。两层共 64 个旧 BRAM 字均被排除在当次写回和读回之外，旧数据命中计数为零。

### 周期收益归因

从两层分块性能表直接加总，空组跳过在各状态的节省如下。

| 状态 | B/B 拍数 | E/E 拍数 | 节省 |
|---|---:|---:|---:|
| LOAD | 26,346,496 | 20,171,776 | 6,174,720 |
| START_K | 65,536 | 50,176 | 15,360 |
| WAIT_K | 19,857,408 | 15,203,328 | 4,654,080 |
| SEND_POST | 16,384 | 12,544 | 3,840 |
| WAIT_POST | 81,920 | 62,720 | 19,200 |
| 合计 | 46,367,744 | 35,500,544 | 10,867,200 |

每个空组节省 11,320 拍，另减少 32 个尾部读请求。两层合计少写 3,932,160 字节激活和 2,211,840 个 64 位权重字，少执行 15,360 个 K 段，少读 30,720 个尾部值。这些访问量按 DUT 内部端口计数。

## 5. 历史对照与复核

本地复核脚本退出码为 0，输出与服务器 [复核记录](p8g13c/p8g13c-layer31-block.f3q4ar/check_results.txt) 一致。另逐行比对 G11 和 G13b 历史表，conv1 的五份表与 [G11 B/E 记录](p8g11/p8g11-layer31-full.BRKl5w) 一致，conv2 的六份表与 [G13b B/E 记录](p8g13b/p8g13b-layer31-full.4JE5EM) 一致。两组的每层周期及整块周期均符合 [预检预测](p8g13c/p8g13c-layer31-block.f3q4ar/preflight.log)。

在 P8G13c 根目录执行以下命令复核。

```powershell
python -B verification/check_p8g13c_layer31_block.py --results 'reports/p8g13c/p8g13c-layer31-block.f3q4ar'
```

| 记录 | conv1 | conv2 | 每层行数 |
|---|---|---|---:|
| Tile 性能 | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv1_tile_perf.csv) | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv2_tile_perf.csv) | 1,024 |
| 空间组 | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv1_groups.csv) | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv2_groups.csv) | 4,096 |
| K 段 | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv1_segments.csv) | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv2_segments.csv) | 57,856 |
| 读回 | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv1_readback.csv) | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv2_readback.csv) | 115,712 |
| 整层周期 | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv1_layer_cycles.csv) | [CSV](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv2_layer_cycles.csv) | 2 |

另有 [conv2 后处理输入](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_conv2_post_inputs.csv) 115,712 行、[层间交接](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_handoff.csv) 100,352 行和 [整块周期](p8g13c/p8g13c-layer31-block.f3q4ar/p8g13c_block_cycles.csv) 2 行。

[VCS 运行脚本](../verification/run_p8g13c_vcs.sh) · [编译清单](../verification/p8g13c_layer31_block.f) · [编译日志](p8g13c/p8g13c-layer31-block.f3q4ar/compile.log) · [仿真日志](p8g13c/p8g13c-layer31-block.f3q4ar/sim.log)

```text
PASS: P8-G13c layer3.1 B/B E/E 2048 Tiles, 50176 HWC per layer, 25-cycle handoff
PASS: P8-G13c VCS log and all 13 CSV files verified
```
