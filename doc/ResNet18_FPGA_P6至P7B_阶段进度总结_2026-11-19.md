# ResNet18 FPGA：P6 接手至 P7-B 阶段进度总结

更新日期：2026-11-19。

**当前结论：已完成跨 K/C 分块累加、代表性大通道卷积整层验证，以及真实预训练权重下两种残差块的端到端行为仿真。最新完成项为 P7-B：`layer2.0` 带 downsample 的完整残差块，用户已提供两项 TB 的 PASS 截图。**

本次按用户要求先停在这里，只整理进度，不继续开发下一阶段。

## 1. 记录范围、工程版本与证据

| 项目 | 当前记录 |
|---|---|
| 课题 | 面向图像分类的卷积神经网络加速器设计与实现 |
| 目标网络 | ResNet18 |
| 本轮接手起点 | 2026-11-17 交接说明中的 P6-B2-3：K Controller 全局 K 地址与接口适配 |
| 本文终点 | P7-B 后处理单元与完整 `layer2.0` 残差块均由用户仿真 PASS |
| 工程目录 | `D:\2026PRJ\fpga-ai-accelerator-main\fpga-ai-accelerator-main` |
| Git 仓库 | `magictrees25/fpga-accelerator` |
| 当前分支 | `p6-ktiling-accum` |
| 编写本文时本地 HEAD | `e2202843d32edb26170ed0e18896d4ed7a635c21`，提交说明 `P7-B` |
| 工作区 | 写入本文前干净；本次仅新增本 Markdown |
| 仿真环境 | 用户使用 Vivado 2023.2 / XSim |
| 仿真执行者 | 用户；本文 PASS 依据本会话提供的控制台日志、截图及确认 |

本轮工作主要包括代码适配、独立 TB、软件 Golden、数据生成和静态核对。助手没有替用户操作 Vivado，也没有把软件计算通过当作 RTL 仿真通过。

**阅读旧文档时的状态说明：** 各阶段“验证说明”是在交付代码时编写，因此常写“尚未仿真、等待用户确认”。随后用户已经依次提供 PASS。本总结记录更新后的状态；旧文档保留为历史交付记录，不再把其中的“待验证”解释成当前仍未完成。

## 2. 接手时已有基础，不计作本轮新增成果

接手依据为 [2026-11-17 P6 交接说明](ResNet18_FPGA_P6进度_2026-11-17.md)。当时已有：

- P5：P=2 数据供给、单共享 Activation BRAM、单共享 Weight BRAM，以及三种卷积模式的共享 PE 计算基础。
- P6-A：拆分 `clear_acc` 与 `clear_pipe`，两个 K-Tile 的 INT32 累加已经通过。
- P6-B1：九个 K-Tile 连续累加已经通过，首段清累加器，后续段保留部分和。
- P6-B2-2：真实同步 BRAM Reader 的全局 K 地址读取已经通过。
- 旧交接文档记录 P6-B2-3 尚未通过，存在 `USE_K_TILE_BASE` / `k_tile_base` 接口与 TB 不一致的问题，需要依据实际当前分支处理。

更早的 P1、P2、7×7 首层、1×1/3×3 代表层及性能优化属于既有成果，不在本文重复展开。

硬件计算基础仍为 8×8 PE，Activation/Weight 为 signed INT8，乘积 INT16，累加 INT32。P=2 表示每个有效 FEED 周期提供两个 K 元素及其两组权重，不能直接等同于全部 64 个 PE 每拍均执行有效 MAC。

## 3. 本轮阶段完成情况

| 阶段 | 本轮完成的内容 | 用户仿真结果 / 验收规模 |
|---|---|---|
| P6-B2-3 | 全局 Reader K 地址与局部 PE K 分离，补齐独立 TB | PASS；9 段主测试、288 请求/FEED、117 DRAIN、72/72 累计快照输出；额外基址/短 K/地址上界与旧模式检查通过 |
| P5 回归 | 确认旧共享 BRAM、多模式计算路径仍正确 | PASS；三种模式、6 次连续运行、1536/1536 输出、模式间不复位 |
| P6-B2-4 | GEMM 自动 K 分段，只有最后一段写回 | 分段版与兼容版均 PASS；各 7 个 job、5103 请求/FEED、27 次最终写回、216/216 输出 |
| P6-B2-5 | 真实 BRAM + 自动 K 调度 + PE + Output BRAM 联合验证 | PASS；2 个 job、9216 请求/FEED、288 段、32 次写回、256/256 输出和读回 |
| P6-C1 | Cin128、1×1/S2 的两次 C chunk 装载与累加 | 局部 PASS；2 个 Tile、64 次装载握手、2048 paired FEED、256/256 输出及读回 |
| P6-C2 | `layer3.0.downsample.0` 整层 | PASS；512 Tile、50176/50176 有效 INT32 输出 |
| P6-C3 | Cin256、1×1/S2 的四次 C chunk；`layer4.0.downsample.0` | 局部 2 Tile PASS；整层 256 Tile、25088/25088 有效输出 PASS |
| P6-C4 | Cin128、3×3/S2/P1；`layer3.0.conv1` 局部 | PASS；3 个局部 Tile、384/384 输出及读回 |
| P6-C5 | `layer3.0.conv1` 整层 | PASS；512 Tile、50176/50176 有效输出 |
| P6-C6 | Cin256、3×3/S2/P1；`layer4.0.conv1` | 局部 3 Tile、384/384 PASS；整层 256 Tile、25088/25088 有效输出 PASS |
| P7-A | 真实 `layer1.0` identity 残差块 | 单元 256/256 PASS；完整块 784 Tile、401408/401408 INT32、200704/200704 最终 INT8 PASS |
| P7-B | 真实 `layer2.0` downsample 残差块 | 单元 256/256 PASS；完整块 2352 Tile、301056/301056 INT32、100352/100352 最终 INT8 PASS |

P6-B2-4 后，用户还确认原 `tb_gemm_mn_controller_mem_p2` 和 `tb_p5_multimode_6runs` 回归通过。这是对应修改后的回归记录，不代表本次写文档时重新运行了全部历史 TB。

## 4. P6-B：从分段累加到真实 BRAM 联合计算

### 4.1 P6-B2-3：局部 K 和全局 K 分离

验证关系为 `fetch_k_base = k_tile_base + local_k`。全局地址用于 Reader，局部 K 仍从零开始，用于 FEED 调度和 PE 行映射。

用户日志确认：

- 主测试九段，每段 K=64，基址依次为 0、64、128……512。
- 9 次流水线清理、1 次累加器清零，累计部分和保留正确。
- global 模式和 legacy 模式分别检查；legacy 模式忽略未连接值的 base 输入。
- 额外覆盖 base=6、base=14、K=2/10、最后一个地址 65535。
- 请求、局部 K、配对数据、全部 64 个 PE 累加值和快照检查通过。

```text
PASS: P6-B2-3 GLOBAL K ADDRESS AND INT32 ACCUMULATION
```

### 4.2 P6-B2-4：自动 K-Tile 调度

`gemm_mn_controller_mem_p2` 增加 `K_TILE_SIZE` 参数：0 保持兼容路径，64 启用自动分段。第一段清累加器，后续段仅清流水线，最终段完成后才写输出。

覆盖 K=128、576、130、10、64、66 等配置，检查尾段 K=2、短 K、M 切换清零、配置锁存和重复 start。分段版总计 166 次 K start/done，兼容版 27 次；两者各自的 216 个最终输出均正确。

**本阶段 Reader 为同步模型。** 它证明自动调度和最终写回正确，没有单独证明真实 BRAM 集成或大 Cin 重装载。

### 4.3 P6-B2-5：真实同步存储器集成

接入现有真实 BRAM RTL、Activation/Weight Reader、GEMM、PE 和 Output BRAM，完成两轮 M16/N8/K576 计算。

每轮 144 个 K 段、4608 paired FEED、16 次最终写回、128 个 INT32 输出。两轮不复位，第二轮 128 个缓存结果变化并正确覆盖。输出经同步 BRAM 逐 lane 读回，不以写回快照代替实际读取。

这里的“真实 BRAM”指可综合的同步存储 RTL 参与行为仿真，不表示已经完成上板、实现后时序仿真或物理 BRAM 性能测量。

## 5. P6-C：大 Cin、Host 重装载与整层拼接

### 5.1 与 K 地址分段的区别

P6-B 的自动 K 分段假设全局 K 数据已在 Reader 可访问的存储范围中。P6-C 解决的是另一问题：本地容量有限，下一组输入通道必须由 Host 重新装载。

新增独立顶层，通过 `load_req / load_m_addr / load_c_tile / load_done` 握手，按当前 M 依次计算各 C chunk。Cin128 使用 2 组 Cin64，Cin256 使用 4 组 Cin64。Host 等待与写入期间保留 PE 部分和，只在最后一组完成后写一次最终输出。

原 PE、MAC、K Controller 和已 PASS 顶层保留；没有把整张输入、所有通道一次性扩到片上 BRAM，也没有在此阶段实现 DDR/AXI DMA。

### 5.2 已验证的完整卷积层

P6-C 使用按真实层尺寸构造的有符号测试数据与独立标准卷积 Golden；这些测试不是加载预训练权重的分类推理。

| 阶段 / 层 | 输入 H×W×Cin | 卷积 K/S/P | 输出 H×W×Cout | 完整 GEMM K | C chunk |
|---|---|---|---|---:|---|
| C2 / `layer3.0.downsample.0` | 28×28×128 | 1×1 / 2 / 0 | 14×14×256 | 128 | 2×64 |
| C3 / `layer4.0.downsample.0` | 14×14×256 | 1×1 / 2 / 0 | 7×7×512 | 256 | 4×64 |
| C5 / `layer3.0.conv1` | 28×28×128 | 3×3 / 2 / 1 | 14×14×256 | 1152 | 2×576 |
| C6 / `layer4.0.conv1` | 14×14×256 | 3×3 / 2 / 1 | 7×7×512 | 2304 | 4×576 |

上述各配置硬件输出 Tile 固定为 4×4×8，M16/N8；表中的 C chunk 数值是每组输入通道对应的 K 元素数。

| 指标 | C2 | C3 整层 | C5 | C6 整层 |
|---|---:|---:|---:|---:|
| Tile / start / done | 512 | 256 | 512 | 256 |
| C chunk 装载握手 | 16384 | 16384 | 16384 | 16384 |
| paired FEED | 524288 | 524288 | 4718592 | 4718592 |
| 最终输出写字（每字 8×INT32） | 8192 | 4096 | 8192 | 4096 |
| 物理输出与同步读回 | 65536 | 32768 | 65536 | 32768 |
| 有效全局输出 | 50176 | 25088 | 50176 | 25088 |
| 空间尾部输出，检查为零后丢弃 | 15360 | 7680 | 15360 | 7680 |

### 5.3 边界处理结论

- 图像 padding 与输出 Tile 的空间尾部是两类不同情况，分别计数。
- 14×14 和 7×7 不能完全覆盖固定 4×4 Tile；无效 M 的整个输入窗口置零，物理计算和读回仍检查，但不拼入全局结果。
- 不能仅根据输入是否越界处理尾 Tile：一个无效输出的窗口仍可能覆盖部分有效输入，必须先判断输出坐标。
- Global HWC 拼接取自实际 BRAM 读回；每个有效输出位置恰好写一次。
- 验证了边界 padding、通道组权重切换、连续 start、缓存覆盖、等待超时、部分和保持和最终写回。

## 6. P7-A：真实 identity 残差块已 PASS

目标为 `layer1.0`，输入与输出均为 56×56×64，主分支两层 3×3/S1/P1，捷径为 identity。

使用 torchvision ResNet18 `IMAGENET1K_V1` 预训练权重和 PyTorch Hub 示例图像。软件计算 FP32 stem 得到本块输入，再进行明确的整数化；Golden 为独立完整张量卷积，并经第二套软件卷积核对。

块内实际路径：

```text
量化输入 X ────────────────────────────────────┐
    ↓                                         │
DUT Conv1 → BN 融合偏置 / Q24 / ReLU            │
    ↓                                         │
同步读回 mid_actual → DUT Conv2                 │
    ↓                                         │
BN 融合偏置 / Q24 → 加原始量化 X ←───────────────┘
    ↓
ReLU / INT8 饱和 → 同步读回 → 全局拼接
```

第二层确实消费 DUT 第一层的读回值，没有用 Golden 替代中间激活。两层复用一个 P5 共享卷积核心，TB 调度 8×8×8 Tile。

用户已确认后处理单元 256/256 向量 PASS，并提供完整块日志：

```text
PASS: P7-A REAL RESNET18 layer1.0 RESIDUAL BLOCK, 784 Tiles, 401408/401408 INT32 accumulators, 200704/200704 final INT8 outputs
```

实际截图中的计数：784 次 start/done、14450688 paired FEED、50176 次 raw 写入、50176 次 quant 写入、401408 次同步 lane 读回。783 次权重重装载切换，357061 个变化缓存 lane；padding 装载 282624 字节，FEED 中 padding 标量 684032 个。

## 7. P7-B：真实 downsample 残差块已 PASS

目标为 `layer2.0`，输入 56×56×64，输出 28×28×128。包含三条卷积计算路径：

| mode | 运算 | K 与分块 | 后处理 |
|---|---|---|---|
| 0 | downsample：1×1/S2，Cin64→Cout128 | K64，一组 | BN 融合偏置与 Q24；保存带符号 INT32，不能提前 ReLU |
| 1 | Conv1：3×3/S2/P1，Cin64→Cout128 | K576，一组 | BN 融合偏置与 Q24，ReLU/INT8 |
| 2 | Conv2：3×3/S1/P1，Cin128→Cout128 | 两组 K576，保留部分和 | BN 融合偏置与 Q24，加实际 shortcut，再 ReLU/INT8 |

三阶段复用一个 PE 阵列。TB 将当前 M/C 的窗口按局部 K 顺序写入 BRAM；该方案是 **Host 窗口装载接口**，stride/padding 的窗口提取由 TB 完成，不是新实现的全图硬件地址调度器。

捷径与 Conv2 分别重定标到同一输出尺度再相加。捷径在相加前保留负值，避免错误地复用 P7-A 的非负 INT8 输出契约。

mode 2 的激活来自 DUT mode 1 的实际读回；shortcut 来自 DUT mode 0 的实际读回。两阶段均不允许用 Golden 数组直接供给最终计算。

用户已确认后处理单元 256/256 PASS，完整块日志为：

```text
PASS: P7-B REAL RESNET18 layer2.0 DOWNSAMPLE RESIDUAL BLOCK, 2352 Tiles, 301056/301056 INT32 accumulators, 100352/100352 final INT8 outputs
```

实际截图确认：

- 一个 DUT、一次复位、2352 次 start/done；每阶段 784 Tile。
- 50176 次装载确认/K segment，11239424 paired FEED。
- 37632 次 raw 写入与 37632 次 post 写入，301056 个结果及同步读回。
- 保留了 44674 个负值 shortcut；234225 个缓存 lane 发生变化并通过覆盖检查。
- padding 标量装载和 FEED 数均为 850944。
- Conv2 的两个 C chunk 累加、64 个 PE 部分和、Host 等待保持和最终写回检查通过。

## 8. 量化与 Golden 的统一口径

P7 的 BN 在软件中折叠到卷积权重和偏置，RTL 执行 INT8 卷积累加和整数偏置/重定标。并不是在 RTL 中保留一套独立浮点 BN。

使用按输出通道的权重量化、非负激活量化、zero point=0、Q24 非负乘数。舍入为最近整数，恰好半整数时远离零。

```text
branch = round_away((INT32_acc + bias_q) * multiplier / 2^24)
final  = clamp(branch + aligned_skip, 0, 127)
```

P7-A 的 identity 输入/输出共用尺度；P7-B 的投影捷径通过独立 multiplier 对齐到最终输出尺度。主分支或捷径均不能在残差相加前错误地裁剪掉负贡献。

两项验证使用真实权重和真实图像，但采用**单图校准的明确整数契约**，不是 ImageNet 数据集精度评估，也不声称与某个框架 INT8 后端逐位兼容。

软件误差记录如下，不是分类准确率，也不是本次重新测得的硬件性能：

| 块 | 反量化后与原 FP32 输出的 MAE | 相对 L2 误差 |
|---|---:|---:|
| P7-A `layer1.0` | 约 0.0110152 | 约 2.83035% |
| P7-B `layer2.0` | 约 0.00724548 | 约 4.08932% |

模型、图像来源、SHA256、框架版本、scales 和各通道参数分别保存在 [P7-A manifest](../reference/p7a_layer1_0/manifest.json) 与 [P7-B manifest](../reference/p7b_layer2_0/manifest.json)。已有 `.mem` 可直接用于仿真；完整 checkpoint 缓存在工程之外。

**两个块目前独立验证：** P7-A 输入来自软件 FP32 stem；P7-B 输入来自软件 FP32 stem + 完整 layer1。尚未把 P7-A 的量化输出接着通过 `layer1.1` 再送给 P7-B，不能据此宣称已经跨块串联。

## 9. Design / Simulation 顶层速查

下表模块名不带 `.sv`。RTL 加 Design Sources，TB 加 Simulation Sources。设置 Design Top 不表示相应配置已经完成综合或时序收敛。

| 范围 | Design / Synthesis Top | Simulation Top |
|---|---|---|
| P6-B2-3 | 控制器/阵列单元验证，无需切换系统综合顶层 | `tb_p6b2_kctrl_global_k` |
| P6-B2-4 | `gemm_mn_controller_mem_p2` 为被测模块；行为仿真无需切换系统综合顶层 | `tb_p6b2_gemm_ktile_scheduler` |
| P6-B2-5 | TB 内组合现有模块，无新增系统综合顶层 | `tb_p6b2_real_bram_gemm` |
| P6-C1 / C2 | `fpga_system_top_p6_1x1_c128_tile` | `tb_fpga_system_top_p6_1x1_c128_tile`；`tb_fpga_system_top_p6_1x1_c128_full_layer` |
| P6-C3 | `fpga_system_top_p6_1x1_c256_tile` | `tb_fpga_system_top_p6_1x1_c256_tile`；`tb_fpga_system_top_p6_1x1_c256_full_layer` |
| P6-C4 / C5 | `fpga_system_top_p6_3x3s2_c128_tile` | `tb_fpga_system_top_p6_3x3s2_c128_tile`；`tb_fpga_system_top_p6_3x3s2_c128_full_layer` |
| P6-C6 | `fpga_system_top_p6_3x3s2_c256_tile` | `tb_fpga_system_top_p6_3x3s2_c256_tile`；`tb_fpga_system_top_p6_3x3s2_c256_full_layer` |
| P7-A | `fpga_system_top_p7_residual_tile` | 先 `tb_p7_requant_residual`，再 `tb_fpga_system_top_p7_layer1_block` |
| P7-B | `fpga_system_top_p7b_downsample_tile` | 先 `tb_p7b_requant_branch`，再 `tb_fpga_system_top_p7b_layer2_block` |

Cin256 1×1 两个入口依赖公共检查文件 `tb_p6_1x1_c256_common.sv`，复现时要一起加入 Simulation Sources。各阶段所需其余依赖及路径规则见原验证说明。

## 10. 文件、文档与 Git 索引

| 阶段 | 当前历史提交 | 详细记录 |
|---|---|---|
| P6-B2-3 | `5f72f99` | 原 P6 交接说明 + 本文更新状态 + `tb_p6b2_kctrl_global_k.sv` |
| P6-B2-4 | `3b2935a` | [自动 K 调度](ResNet18_FPGA_P6_B2_4_验证说明_2026-11-18.md) |
| P6-B2-5 | `2ca29f0` | [真实 BRAM 联合验证](ResNet18_FPGA_P6_B2_5_验证说明_2026-11-18.md) |
| P6-C1 | `df72534` | [Cin128 1×1 局部](ResNet18_FPGA_P6_C1_Cin128_验证说明_2026-11-18.md) |
| P6-C2 | `9cf0859` | [Cin128 1×1 整层](ResNet18_FPGA_P6_C2_Cin128整层_验证说明_2026-11-18.md) |
| P6-C3 | `5b3351a` | [Cin256 1×1](ResNet18_FPGA_P6_C3_Cin256_验证说明_2026-11-18.md) |
| P6-C4 | `dd75267` | [Cin128 3×3 局部](ResNet18_FPGA_P6_C4_3x3S2_Cin128_验证说明_2026-11-18.md) |
| P6-C5 | `5fff813` | [Cin128 3×3 整层](ResNet18_FPGA_P6_C5_3x3S2_Cin128整层_验证说明_2026-11-18.md) |
| P6-C6 | `b2b20b5` | [Cin256 3×3](ResNet18_FPGA_P6_C6_3x3S2_Cin256_验证说明_2026-11-19.md) |
| P7-A | `af9606c` | [真实 identity 残差块](ResNet18_FPGA_P7_A_真实残差块验证_2026-11-19.md) |
| P7-B | `e220284` | [真实 downsample 残差块](ResNet18_FPGA_P7_B_layer2_downsample_验证说明_2026-11-19.md) |

提交信息来自编写本文时的本地 Git 历史，不代表本文新做了远端同步或自动提交。PASS 依据用户仿真证据，而不是仅凭提交名称推断。

P7 新增的后处理和参考文件：

- P7-A：`rtl/requant_residual_p7.sv`；`reference/generate_p7a_residual.py`；`reference/check_p7a_vectors.py`；`reference/p7a_layer1_0/`。
- P7-B：`rtl/requant_branch_p7b.sv`；`reference/generate_p7b_downsample.py`；`reference/check_p7b_vectors.py`；`reference/p7b_layer2_0/`。
- 具体仿真截图由用户在会话中提供；本文摘录核心结果，不声称截图文件已经归档到仓库。正式论文归档时可另保存原始 transcript、截图和运行版本。

## 11. 当前已证明与尚未证明的内容

### 已有验证证据

- 跨 K 段及跨 C 组累加、clear_acc/clear_pipe 分离、最后一段写回正确。
- 指定代表层的大 Cin、stride、padding、空间尾 Tile、整层 HWC 拼接正确。
- 实际 BRAM 接口读写、权重切换、重复启动和缓存覆盖正确。
- 真实权重下 identity 与 downsample 两种残差块，在各自输入与量化规范内，块内端到端行为仿真正确。
- P7 的下一层/相加输入来自前阶段 DUT 实际读回，而非软件 Golden 替代。

### 尚未完成，不能扩大结论

- `layer1.0 → layer1.1 → layer2.0` 等跨残差块实际数据串联与尺度衔接。
- 完整 ResNet18 所有块、所有算子的一体化执行；不能由代表层测试推定所有配置均已覆盖。
- 硬件化的全网调度、完整特征图缓存、权重流管理和跨层数据复用。
- 与新数据路径完整集成的 stem、池化、全局平均池化、FC 和最终分类流程。
- 多图像/数据集量化校准和 Top-1/Top-5 精度评估。
- AXI/DDR/DMA、PS 端软件、目标板系统集成与实际硬件部署。
- 新 P6/P7 顶层的 LUT/FF/DSP/BRAM、Implementation 时序及板级性能测量。

既有 P5 文档记录的器件为 Artix-7 `xc7a100tcsg324-1`，目标时钟 100 MHz，特定旧版本已有 WNS 报告。这不等于当前新顶层已经满足 100 MHz，也不等于已经在 Zynq 上部署。Zynq 仍属于课题后续平台方向，本文不新增器件或板卡达标结论。

XSim 的 `$finish` 仿真时间、电脑运行仿真的耗时、设计计算周期和实际板级延迟是不同指标。当前 TB 包含大量 Host 装载与读回，不将这些截图直接换算成部署吞吐或与旧 P1/P2 性能表作无条件比较。

## 12. 恢复工作时的建议起点（尚未开始）

下一阶段建议先做真实连续块的端到端验证，最小目标为 `layer1.0 → layer1.1 → layer2.0`，不直接跳到整网大规模联调。

需要先确定连续执行的整数尺度和 Golden：各块输出如何作为下一块输入，是否需要额外重定标，identity 和投影捷径如何对齐。不能直接拼接目前独立校准的两个 P7 测试文件就宣称跨块正确。

后续验收应检查：前块 DUT 输出真实传给后块、完整特征图与通道顺序一致、没有软件替代块内或块间结果、所有中间张量及最终张量对独立整数 Golden 一致。待此链路通过，再逐步补齐余下块、其他算子、整网调度与部署接口。

恢复前先查看当前 Git 分支、HEAD、工作区和本总结，保留所有已 PASS 文件。后续仍由助手提供代码/TB与检查说明，用户运行 Vivado；每次交付继续明确 Design Top 与 Simulation Top。

**本次停止点：P7-B 完整 downsample 残差块已由用户仿真 PASS；跨块串联尚未开始。本次交付仅新增这份进度总结。**
