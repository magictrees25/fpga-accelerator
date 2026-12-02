# P7-L　从实际 layer1.1 输出回放验证 layer2

P7-K 已通过从量化 RGB 到 `layer1.1` 的串联仿真。这次增加采集和回放两种 Simulation Top。采集模式把 P7-K 通过逐项检查的 `layer1.1` BRAM 读回值写入文件。回放时逐项核对文件，再将数据用于 `layer2.0` 的主支路和投影支路。随后把 `layer2.0` 的实际输出直接送给 `layer2.1` 的主支路和恒等支路。

两个块各自复用 `fpga_system_top_p7b_downsample_tile`。TB 调度 Tile 和搬运交接张量。原 P7-K、P7-C 和 P7-D 入口继续使用自己的默认参数。

## Vivado 操作

关闭当前仿真后，添加一个文件到 Simulation Sources，启动采集入口：

```tcl
set p7l_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sim_1 "$p7l_root/tb/tb_fpga_system_top_p7l_layer2_replay.sv"
set_property top tb_fpga_system_top_p7l_capture_layer1 [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
```

加载后执行 `run all`。采集需要完整重跑一次 P7-K。待控制台显示 `CAPTURE READY` 并打印 P7-K 的 PASS 后，关闭仿真并切换到回放入口：

```tcl
close_sim
set_property top tb_fpga_system_top_p7l_layer2_replay [get_filesets sim_1]
launch_simulation
```

加载后执行 `run all`。调试 `layer2` 时可反复运行回放，使用同一份已保存输入。单独综合两个卷积块硬件时，Design Top 为 `fpga_system_top_p7b_downsample_tile`。

| 预期计数 | 数量 |
| --- | ---: |
| 回放的 `layer1.1` INT8 样本 | 200,704 |
| `layer2.0` Tile（投影和两层卷积） | 2,352 |
| `layer2.0 → layer2.1` 交接的 INT8 样本 | 100,352 |
| `layer2.1` Tile（两层卷积） | 1,568 |
| 最终 `layer2.1` INT8 输出 | 100,352 |

```text
PASS: P7-L layer2.0 -> layer2.1 replay, 3920 tiles, 100352/100352 final INT8 outputs correct
```

默认在 Vivado 工程文件 `fpga_ai_accelerator.xpr` 的同级目录保存 `p7l_layer1_1_dut.txt` 和 `p7l_layer2_1_dut.txt`。第一份是回放输入，第二份是通过后可供下一段使用的实际输出。捕获文件含张量形状、按 HWC 排列的十六进制 INT8 和结束计数。回放校验形状、计数和全部值。可以通过 `+P7L_LAYER1_CAPTURE=<文件>` 或 `+P7L_LAYER2_CAPTURE=<文件>` 覆盖默认路径。

## 整数参考

P7-L 以同一图像的 P7-K 整数链为起点，生成 `reference/p7l_layer2/layer2_0` 和 `reference/p7l_layer2/layer2_1`。软件分别核对投影、4 个主支路卷积的共 501,760 个 INT32 累加与后处理结果，以及 3 组中间 C 分块部分和。两个块的 INT8 输出逐项匹配 P7-D 整网整数快照。

```powershell
python reference/generate_p7l_layer2.py --checkpoint D:/resnetcnn/experiments/p7a_residual/assets/resnet18-f37072fd.pth
```

交付前两个新入口和原有入口已通过静态展开。采集入口沿用 P=1 阵列的 `clear_pipe` 未连接告警。实际捕获文件和 P7-L 仿真结果由 XSim 运行生成。
