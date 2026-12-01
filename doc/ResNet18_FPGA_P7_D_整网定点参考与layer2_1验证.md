# P7-D 整网定点参考和 `layer2.1` 残差块验证

P7-C 的三块串联已在 XSim 通过，共 3,920 个 Tile，100,352 个最终 INT8 输出逐项一致。P7-D 增加整网软件参考和下一个硬件块的测试入口。

## 整网软件参考

`reference/generate_p7d_int8_network.py` 使用同一份 ResNet18 官方预训练权重和 `dog.jpg`。图片先按 torchvision 规则预处理，再转成有符号 INT8。随后用整数卷积、BN 折叠偏置、Q24 重定标和整数残差相加，依次完成首层、最大池化、全部八个残差块、全局平均池化和 FC。FC 产生 1,000 个共同尺度的有符号 INT32 分类分数。

`reference/p7d_int8_network/reference_tensors.npz` 保存输入、stem、每块的卷积中间值与最终输出、全局平均池化结果和分类分数。同目录 `manifest.json` 记录尺寸、量化尺度、截幅数量和与 FP32 的误差。该样例的整数和 FP32 路径均得到 Top-1 `Samoyed`（类别 258）。FP32 数据用于校准和对照，整数路径自行生成后续激活。统计范围是一张图。

从工程根目录重新生成时使用本地已有缓存。

```powershell
python reference/generate_p7d_int8_network.py --cache D:/resnetcnn/experiments/p7a_residual/assets
```

## `layer2.1` RTL 测试

`layer2.1` 是大小为 `28×28×128` 的恒等残差块，两层卷积均为 3×3、stride=1。两层都复用 `fpga_system_top_p7b_downsample_tile` 的 mode 2，每个空间位置分两次 64 通道计算。第一层装载全零捷径，第二层使用第一层的同步读回作为卷积输入，并把原块输入作为捷径送给 RTL。两块边界的共同量化尺度为 `0.03599752591350886`，捷径值可直接扩宽到 INT32 后参与相加。

局部测试从 `reference/p7d_layer2_1/input.mem` 读入完整的边界张量。它来自 P7-C 的 `layer2.0` 标准输出，P7-C 实际 XSim 读回已逐项匹配这些值。这样调试本块时可直接使用已验证数值。该张量和整网软件参考里从定点 stem 开始算出的 `layer2.0` 张量各自独立。

Testbench 逐项检查两个 C 分段的前缀和与完整累加、偏置和重定标后的 INT8 结果、零填充、捷径数据以及 BRAM 同步读回。两层使用同一个 DUT，连续运行。

## Vivado 运行

将 `tb/tb_fpga_system_top_p7d_layer2_1_block.sv` 和 `tb/tb_fpga_system_top_p7d_layer2_1_smoke.sv` 加入 Simulation Sources。设计模块沿用 P7-B 的 `fpga_system_top_p7b_downsample_tile`。

| 顺序 | Simulation Top | 覆盖范围 |
|---|---|---|
| 先跑短测 | `tb_fpga_system_top_p7d_layer2_1_smoke` | 角落 `(0,0)` 和内部 `(4,4)` 两个最终 Tile。含第一层依赖在内共 146 个 Tile，比较 256 个最终 INT8 输出。 |
| 短测通过后跑全块 | `tb_fpga_system_top_p7d_layer2_1_block` | 两层各 784 个 Tile，共 1,568 个。第一层和第二层都核对 100,352 个输出。 |

新仿真启动后执行 `Run All`。TB 会查找工程 `reference/p7d_layer2_1`。若使用自定义仿真目录，在 xsim additional options 中增加以下设置。

```text
-testplusarg P7D_LAYER21_DATA_DIR=D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reference/p7d_layer2_1
```

预期结束行分别为：

```text
PASS: P7-D layer2.1 smoke, 146 Tiles, 256/256 final INT8 outputs correct
PASS: P7-D layer2.1 full block, 1568 Tiles, 100352/100352 final INT8 outputs correct
```

软件已从图片算到分类分数。`layer2.1` 的两层完整输出和 C 分段参考已经独立核对，两个仿真顶层都通过 slang 静态编译与层次展开。硬件功能状态由 XSim 运行日志确认。
