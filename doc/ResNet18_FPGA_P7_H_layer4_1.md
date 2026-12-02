# P7-H　ResNet18 layer4.1 残差块验证

`layer4.1` 是 ResNet18 的最后一个残差块。输入和输出均为 7×7×512。两层卷积使用 3×3、stride 1、padding 1，每个输出通道的 K=4,608，分成 8 批 K=576 累加。两层都复用已通过 P7-G 的 `fpga_system_top_p7g_layer4_0_tile` 模式 2，`conv1` 的 shortcut 置零，`conv2` 加入块输入作为恒等 shortcut。TB 将 `conv1` 的真实 BRAM 读回值送给 `conv2`。

块输入取 P7-G 整块仿真已比对的 `reference/p7g_layer4_0/output.mem` 最后一帧。P7-D 从图像开始独立计算的 `layer4.0` 软件快照与这个输入有 1,109 项差异。用同一 `layer4.1` 软件实现分别接入这两个输入，能分别重现本阶段 Golden 和 P7-D 的两个卷积输出。后续接分类头时，需要让 Golden 和 DUT 使用同一条输入链的 `layer4.1` 结果。

## Vivado/XSim

**Design Top** 为现有模块 `fpga_system_top_p7g_layer4_0_tile`，其源文件在 `rtl/fpga_system_top_p7g_layer4_0_tile.sv`。本阶段新增两个 **Simulation Sources**。

关闭已有仿真后，在 Vivado Tcl Console 添加文件并启动短测。

```tcl
set p7h_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sim_1 [list "$p7h_root/tb/tb_fpga_system_top_p7h_layer4_1_block.sv" "$p7h_root/tb/tb_fpga_system_top_p7h_layer4_1_smoke.sv"]
set_property top tb_fpga_system_top_p7h_layer4_1_smoke [get_filesets sim_1]
launch_simulation
```

加载后执行 `run all`。短测覆盖左上和右下各一个 `conv2` Tile。两个 Tile 的 3×3 窗口需要全图四个空间 Tile 提供激活，所以 `conv1` 先计算全部 256 个 Tile。短测有 15 个输出能检出遗漏恒等 shortcut 的错误，4 个输出能检出主支路在残差相加前误做 ReLU 的错误。

短测通过后，在 Tcl Console 切到整块测试。

```tcl
close_sim
set_property top tb_fpga_system_top_p7h_layer4_1_block [get_filesets sim_1]
launch_simulation
```

加载后执行 `run all`。

| 预期计数 | 短测 | 整块 |
| --- | ---: | ---: |
| 两层合计 Tile | 258 | 512 |
| C 分块装载与确认 | 33,024 | 65,536 |
| 成对 FEED 周期 | 9,510,912 | 18,874,368 |
| 后处理 BRAM 写入 | 4,128 | 8,192 |
| 核对后排除的空间尾部读回 | 7,736 | 15,360 |
| 最终有效 INT8 元素 | 200 | 25,088 |

```text
PASS: P7-H layer4.1 smoke, 258 Tiles, 200/200 final INT8 outputs correct
PASS: P7-H layer4.1 full block, 512 Tiles, 25088/25088 final INT8 outputs correct
```

TB 对比每个空间位置 C0–C6 的部分和与 C7 的最终累加结果，检查仅在 C0 清空累加器、仅在 C7 后写回，以及边界补零、读回时序和全局 HWC 覆盖。

## 参考数据

向量在 `reference/p7h_layer4_1/`，可通过 `+P7H_LAYER41_DATA_DIR=<目录>` 指定数据目录。需要重建时，在工程目录用相同 checkpoint 运行生成脚本。

```powershell
python reference/generate_p7h_layer4_1.py --checkpoint D:/resnetcnn/experiments/p7a_residual/assets/resnet18-f37072fd.pth
```

交付时两个 TB 和复用的设计顶层已通过静态展开。软件独立复核了 14 组中间部分和、50,176 个最终卷积累加结果、50,176 个后处理结果及两组尾部向量。Vivado 短测与整块仿真待执行。
