# P7-K　量化图像到 layer1.1 的串联验证

在一次 XSim 仿真中，P7-J 从 `224×224×3` INT8 图像运行完整 Stem。TB 按 HWC 搬运全部 `56×56×64` 个 MaxPool 实际读回值到 P7-C 的残差块 TB。P7-C 在完整接收并核对张量后开始计算，Stem 数据用于 `layer1.0` 的第一层卷积和恒等支路。后面三个卷积使用已有 RTL 的实际读回。

**本阶段为 TB 调度的串联验证。** Stem 使用现有 `fpga_system_top_p7j_stem_tile`，两个残差块共用一个 `fpga_system_top_p7_residual_tile`。P7-J 和 P7-C 的 TB 新增可选的串联参数，原有顶层按默认参数运行。

## 参考数据

`reference/p7k_stem_layer1/` 使用 P7-J 入口对应的量化参数，逐项匹配 P7-D 的 `stem`、`layer1.0.conv1`、`layer1.0`、`layer1.1.conv1` 和 `layer1.1`。P7-C 的旧单测使用从浮点 Stem 量化得到的输入，和本次整数卷积加池化得到的张量有 15,513 项差异。P7-K 使用新参考作比较，实际仿真输入由 P7-J DUT 读回。

使用本地 checkpoint 重建数据：

```powershell
python reference/generate_p7k_stem_layer1.py --checkpoint D:/resnetcnn/experiments/p7a_residual/assets/resnet18-f37072fd.pth
```

默认从工程的 `reference/` 加载数据。自定义目录可分别用 `+P7J_STEM_DATA_DIR=<目录>` 和 `+P7K_LAYER1_DATA_DIR=<目录>` 指定。

## Vivado 仿真

Simulation Top 是 `tb_fpga_system_top_p7k_stem_layer1`。已有工程包含所需的两个设计文件、P7-J Stem TB 和 P7-C layer1 TB。关闭当前仿真后，添加一个新文件到 Simulation Sources：

```tcl
set p7k_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sim_1 "$p7k_root/tb/tb_fpga_system_top_p7k_stem_layer1.sv"
set_property top tb_fpga_system_top_p7k_stem_layer1 [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
```

加载后执行 `run all`。两个设计顶层分别用于单独综合，这次串联由 Simulation Top 完成。长仿真会打印 Stem Tile、实际样本搬运和各卷积进度。

| 预期计数 | 数量 |
| --- | ---: |
| Stem Tile | 1,568 |
| Stem 到 layer1.0 的 HWC 样本 | 200,704 |
| layer1.0 主支路读取的有效 Stem 字节（含窗口重用） | 2,367,488 |
| layer1.0 恒等支路装载的 Stem 字（每字 8 个通道） | 25,088 |
| layer1.0 与 layer1.1 四层卷积 Tile | 1,568 |
| 四层卷积的 INT32 累加与 INT8 读回 | 各 802,816 |
| layer1.1 最终 INT8 输出 | 200,704 |

```text
INFO: P7-K transferred 200704 live Stem INT8 samples in HWC order
PASS: P7-K RGB -> Stem -> layer1.1, 3136 tiles, 200704/200704 final INT8 outputs correct
```

交付前软件独立复核了四层卷积和残差加法。新串联顶层及旧 P7-J、P7-C 测试入口已通过静态展开。其中包含 Stem 的入口沿用 P=1 阵列的 `clear_pipe` 未连接告警。P7-K 的 XSim 仿真待运行。
