# P7-C 扩展：串联三个 ResNet18 残差块

前一轮 `layer1.0 → layer1.1` 已在 XSim 中通过，用户日志显示 1,568 个 Tile 和 `200704/200704` 个最终 INT8 输出正确。本轮接上 `layer2.0`，检查两路降采样、跨输入通道分块累加和残差相加。使用原来的两个 RTL 顶层，由 Testbench 依次驱动两个 DUT，并传递完整的 INT8 特征图。

```text
stem → layer1.0 → layer1.1 → DUT 同步读回 56×56×64
                                        ├→ layer2.0 投影捷径（1×1/S2） ┐
                                        └→ layer2.0 conv1（3×3/S2）    │
                                                 → conv2（3×3/S1）+ 残差加法 → 28×28×128
```

`layer1.1` 的输出尺度与原 `layer2.0` 入口同为 `0.03741808012714536`，可直接传递 INT8。`layer2.0` 继续使用 P7-B 的权重、偏置和乘数，重新生成各阶段的 INT32、量化输出及 conv2 前 64 个输入通道的部分和参考。投影捷径保持带符号结果，到相加后再做 ReLU。

## Vivado 运行顺序

Simulation Sources 中应包含以下三个文件，依赖的 Design Sources 已在 P7-A、P7-B 中使用。

- `tb/tb_fpga_system_top_p7c_layer1_chain.sv`
- `tb/tb_fpga_system_top_p7b_layer2_block.sv`
- `tb/tb_fpga_system_top_p7c_layer2_chain.sv`

| 运行顺序 | Simulation Top | 输入与覆盖 |
|---|---|---|
| 先跑短测 | `tb_fpga_system_top_p7c_layer2_smoke` | 用软件整数输出检查 `layer2.0`。最终检查角落 `(0,0)` 的通道 0–7 和内部 `(4,4)` 的通道 120–127，共 256 个输出。两组 conv2 的输入与捷径均来自本次 `layer2.0` DUT 的实际读回。 |
| 再跑全量 | `tb_fpga_system_top_p7c_layer2_chain` | 先实际仿真 `layer1.0 → layer1.1`，从 DUT 读回全部 200,704 个 INT8 元素，再喂给 `layer2.0` 的主分支与投影捷径。覆盖七层卷积和 3,920 个 Tile，逐项比较 100,352 个最终输出。 |

两次均使用 `Run All`。短测为两组最终 Tile 先完成其依赖的 `conv1` 邻域及投影捷径，总计 148 个 Tile。全量在前两块的每层卷积中每完成 98 个 Tile 输出进度，进入 `layer2.0` 后每 32 个 Tile 左右输出进度。

用于单独综合的 Design Top 仍是 `fpga_system_top_p7_residual_tile`（前两块）和 `fpga_system_top_p7b_downsample_tile`（第三块）。三块相连的顶层属于仿真层级。

如果仿真目录不同，在 xsim additional options 中按需补充路径。默认路径按当前仓库的 Vivado 工程位置设置。

```text
-testplusarg P7C_DATA_DIR=D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reference/p7c_layer1_chain
-testplusarg P7C_LAYER2_DATA_DIR=D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reference/p7c_layer2_chain
-testplusarg P7B_DATA_DIR=D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/reference/p7b_layer2_0
```

重新生成第三块参考文件时，在仓库根目录运行 `python reference/generate_p7c_layer2_chain.py`。脚本读取现有两套 MEM 文件与量化记录，先核对模型、图像、尺度与文件哈希，再计算完整张量。

## 预期日志与验证状态

```text
PASS: P7-C layer2.0 smoke, 2 final tiles, 256/256 INT8 outputs correct
PASS: P7-C layer1.0 -> layer1.1 -> layer2.0, 3920 Tiles, 100352/100352 final INT8 outputs correct
```

两条日志分别来自短测和全量仿真。软件已逐项复核 3 个阶段的 INT32 和后处理输出，以及 conv2 第一段的部分和。若误用原 P7-B 输入，投影和主分支 conv1 分别有 100,222 和 100,327 个累加值改变。若提前对投影结果做 ReLU，最终有 16,497 个输出改变。

原有两个仿真顶层和本轮新增的两个仿真顶层均通过 slang 静态编译与层级展开。本轮短测与全量的功能结果以 XSim 运行日志为准。
