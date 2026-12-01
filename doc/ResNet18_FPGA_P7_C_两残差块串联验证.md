# P7-C：ResNet18 `layer1.0 → layer1.1` 串联验证

本次验收范围为两个相邻的 identity 残差块。每块包含两层 3×3、stride=1 卷积，所有输入和输出张量均为 `56×56×64`。复用 P7-A 的 `fpga_system_top_p7_residual_tile`，同一个 DUT、一次复位、顺序执行四层卷积。整图中间缓冲、Tile 装载、启动、同步读回和拼接由 Testbench 组织。

## 数据实际怎样走

```text
预先量化的 stem 特征图
   ├→ layer1.0 conv1 → DUT 读回 → layer1.0 conv2 + identity → DUT 读回 A
   └─────────────────────────────────────↑

第一块的 DUT 读回 A
   ├→ layer1.1 conv1 → DUT 读回 → layer1.1 conv2 + identity → DUT 读回 B
   └─────────────────────────────────────↑
```

只有 stem 来自 `input.mem`。每层后续使用的 INT8 激活来自 DUT 输出 BRAM 的同步读回。第二块的主分支和 identity 捷径都使用第一块的最终 INT8 读回。`acc.mem` 和 `output.mem` 只参与逐项比较。二者由 Python 按完整特征图尺寸计算，和仿真的 Tile 调度分开。

两块的输入和最终输出共用 INT8 尺度 `0.03741808012714536`，使现有 RTL 可以直接做 identity 相加。每块 conv1 的中间特征图各自用一个尺度。使用 P7-A 相同的 torchvision ResNet18 `IMAGENET1K_V1` checkpoint 和 `dog.jpg`，在一张图上校准。块边界的尺度重新确定，所以不能混用独立 P7-A 的 MEM 文件。

## Vivado 设置

| 项目 | 模块 |
|---|---|
| Design Sources 顶层 | `fpga_system_top_p7_residual_tile`，沿用 P7-A |
| Simulation Sources 新增文件 | `tb_fpga_system_top_p7c_layer1_chain.sv` |
| Simulation Top | `tb_fpga_system_top_p7c_layer1_chain` |

将新 TB 加入 Simulation Sources，设置仿真顶层后运行 `Run All`。使用默认工程位置时，TB 会尝试从工程下的 `reference/p7c_layer1_chain` 查找六个 `.mem`。如果仿真目录不同，或直接使用工作区的交付文件，在 xsim additional options 中增加以下一项：

```text
-testplusarg P7C_DATA_DIR=D:/resnetcnn/experiments/p7c_layer1_chain/reference/p7c_layer1_chain
```

重新生成时，在工程根目录运行：

```powershell
python reference/generate_p7c_layer1_chain.py --cache D:/resnetcnn/experiments/p7a_residual/assets
```

## 验收和当前状态

| 检查 | 期望值 |
|---|---:|
| 4 层卷积，每层 392 个 Tile | 1,568 次启动及完成 |
| P=2 成对 FEED | 28,901,376 对 |
| INT32 原始累加结果 | 802,816 个逐项比较 |
| INT8 输出 BRAM 读回 | 802,816 个逐项比较 |
| 第一块读回传给第二块主分支的有效装载量（含重复访问，扣除补零） | 2,367,488 字节 |
| 第一块读回传给第二块捷径的装载量 | 25,088 个 64-bit 字，即 200,704 个 INT8 元素 |
| 第二块最终输出 | 200,704 / 200,704 正确 |

通过时应出现四条 `LAYER PASS` 以及以下总结果：

```text
PASS: P7-C RESNET18 layer1.0 -> layer1.1, 1568 Tiles, 200704/200704 final INT8 outputs correct
```

软件参考已生成并以独立的整张量计算复核。将第二块主分支误接 stem 会改变 200,693 个累加结果，将捷径误接 stem 会改变 148,870 个最终输出。新 Testbench 已与现有 RTL 一起通过 slang 静态编译和层次展开。XSim 功能结果以实际运行日志为准。

这一步通过后，下一项验证是接入 `layer2.0` 并统一该块入口的整数尺度，覆盖降采样与投影捷径。
