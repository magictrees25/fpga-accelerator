# P7-G　ResNet18 layer4.0 残差块验证

P7-F 的 `layer3.1` 整块 XSim 已通过 50,176/50,176 项对比。P7-G 取该阶段校验过的整数参考输出作为入口，输入为 14×14×256，输出为 7×7×512。块内主支路第二层使用 DUT 的 `conv1` BRAM 读回值，残差加法使用 DUT 的带符号 shortcut 读回值。TB 调度三个阶段并按全局 HWC 坐标拼接。

## RTL 适配

| 阶段 | 卷积配置 | C 分块及每块 K | 后处理 |
| --- | --- | --- | --- |
| Shortcut | 1×1，stride 2，padding 0 | 4×64 | 保留有符号 INT32 重定标结果 |
| `conv1` | 3×3，stride 2，padding 1 | 4×576 | 重定标、ReLU，输出 INT8 |
| `conv2` | 3×3，stride 1，padding 1 | 8×576 | 重定标后与 shortcut 相加，执行 ReLU 并饱和到 [0, 127] |

设计顶层 `fpga_system_top_p7g_layer4_0_tile` 复用 P=2 阵列、K 控制器、BRAM 和后处理模块。本阶段将 C 分块编号扩大到 3 位，每个输出位置仅在 C0 清空累加器，只在末块完成后写回结果。每个 Tile 覆盖 4×4 个空间位置和 8 个输出通道。TB 对图像边界补零，也检查 7×7 输出边界以外的 Tile 位置并将其排除在拼接之外。

## Vivado/XSim

将 `rtl/fpga_system_top_p7g_layer4_0_tile.sv` 加入 **Design Sources**，将 `tb/tb_fpga_system_top_p7g_layer4_0_block.sv` 和 `tb/tb_fpga_system_top_p7g_layer4_0_smoke.sv` 加入 **Simulation Sources**。已有 P7-F 工程的共享 RTL 可直接复用。将本阶段独立综合时，选择 `fpga_system_top_p7g_layer4_0_tile` 作为 **Design Top**。

关闭已有仿真窗口后，在 Vivado Tcl Console 添加新源并启动短测。

```tcl
set p7g_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sources_1 "$p7g_root/rtl/fpga_system_top_p7g_layer4_0_tile.sv"
add_files -fileset sim_1 [list "$p7g_root/tb/tb_fpga_system_top_p7g_layer4_0_block.sv" "$p7g_root/tb/tb_fpga_system_top_p7g_layer4_0_smoke.sv"]
set_property top tb_fpga_system_top_p7g_layer4_0_smoke [get_filesets sim_1]
launch_simulation
```

加载完成后执行 `run all`。短测检查左上和右下各一个最终 Tile，且上游 `conv1` 的四个空间 Tile 全部计算，以覆盖这两个窗口所需的相邻位置。短测通过后，在 Tcl Console 切换为整块测试。

```tcl
close_sim
set_property top tb_fpga_system_top_p7g_layer4_0_block [get_filesets sim_1]
launch_simulation
```

加载完成后执行 `run all`。

| 预期计数 | 短测 | 整块 |
| --- | ---: | ---: |
| 三阶段合计 Tile | 260 | 768 |
| C 分块装载及确认 | 16,768 | 65,536 |
| 成对 FEED 周期 | 4,796,416 | 14,680,064 |
| 后处理 BRAM 写入 | 4,160 | 12,288 |
| 读取并检查的空间尾部元素 | 7,792 | 23,040 |
| 最终有效 INT8 元素 | 200 | 25,088 |

```text
PASS: P7-G layer4.0 smoke, 260 Tiles, 200/200 final INT8 outputs correct
PASS: P7-G layer4.0 full block, 768 Tiles, 25088/25088 final INT8 outputs correct
```

向量在 `reference/p7g_layer4_0/`。TB 支持 `+P7G_LAYER40_DATA_DIR=<目录>`，默认查找工程相对路径。需要重建时，在工程目录执行以下命令，并将权重路径替换为本机的 ResNet18 checkpoint 路径。

```powershell
python reference/generate_p7g_layer4_0.py --checkpoint D:/resnetcnn/experiments/p7a_residual/assets/resnet18-f37072fd.pth
```

交付时三个顶层已通过 SystemVerilog 静态展开，软件重新计算了 13 组部分和、75,264 个累加结果和 75,264 个后处理结果。Vivado 短测和整块仿真待执行。
