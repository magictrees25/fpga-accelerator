# P7-F `layer3.1` 恒等残差块验证

输入和输出均为 `14×14×256`。输入是 P7-E `layer3.0` 的最终整数参考，与上一次 XSim 整块读回逐项一致。输入、恒等捷径与最终输出共用 `0.030107051368773452` 的量化尺度。

两层都是 3×3、stride=1、Cin=256。两者都复用 `fpga_system_top_p7e_layer3_0_tile` 的模式 2，每个位置分四批 64 通道计算。第一层给捷径装零，计算重定标和 ReLU。第二层把第一层的 DUT 同步读回作为卷积输入，把原始块输入作为恒等捷径。RTL 在四批累加完后重定标、相加，再做 ReLU。

TB 检查每层 64、128、192 通道的部分和，以及完整 256 通道结果、捷径、BRAM 读回和尾块。对无效输出位置装载全零窗口和零捷径，验证累加为零及量化偏置决定的写回值，并从有效输出中排除这些位置。漏加恒等捷径会改变 13,728 个整块参考输出，其中 50 个在短测范围内。

## Vivado 仿真

Design Sources 继续使用 P7-E 的 `fpga_system_top_p7e_layer3_0_tile`。将本轮两个 `.sv` 文件加入 Simulation Sources。

| 顺序 | Simulation Top | 验收 |
|---|---|---|
| 短测 | `tb_fpga_system_top_p7f_layer3_1_smoke` | 左上角与右下角尾块，共 258 个 Tile，160 个有效最终输出。 |
| 整块 | `tb_fpga_system_top_p7f_layer3_1_block` | 两层各 512 个 Tile，共 1,024 个。最终 50,176 个有效 INT8 输出。 |

关闭旧仿真后，在 Vivado Tcl Console 执行下面的命令。

```tcl
set p7f_tb {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/tb}
add_files -fileset sim_1 [list "$p7f_tb/tb_fpga_system_top_p7f_layer3_1_block.sv" "$p7f_tb/tb_fpga_system_top_p7f_layer3_1_smoke.sv"]
set_property top tb_fpga_system_top_p7f_layer3_1_smoke [get_filesets sim_1]
launch_simulation
```

仿真打开后执行 `run all`。短测通过后，关闭仿真，将 Simulation Top 改为 `tb_fpga_system_top_p7f_layer3_1_block`，重新启动并执行 `run all`。

```text
PASS: P7-F layer3.1 smoke, 258 Tiles, 160/160 final INT8 outputs correct
PASS: P7-F layer3.1 full block, 1024 Tiles, 50176/50176 final INT8 outputs correct
```

TB 默认从工程 `reference/p7f_layer3_1` 加载参考数据。自定义仿真目录可以在 XSim additional options 中指定 `-testplusarg P7F_LAYER31_DATA_DIR=<数据目录绝对路径>`。从仓库根目录重新生成参考文件的命令如下。

```powershell
python reference/generate_p7f_layer3_1.py --checkpoint D:/resnetcnn/experiments/p7a_residual/assets/resnet18-f37072fd.pth
```

已独立复核两层的软件输出、六组部分和以及尾块参考。两个 Simulation Top 均通过 slang 静态编译和层次展开。XSim 功能结果以实际运行日志为准。
