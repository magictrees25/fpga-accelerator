# P7-E `layer3.0` 投影残差块验证

输入 `28×28×128`，输出 `14×14×256`。输入是已与 P7-D 的 `layer2.1` XSim 整块读回逐项匹配的参考快照。量化尺度沿用 P7-D 整网软件参考。测试端负责窗口装载、跨阶段缓冲和输出位置拼接。

| RTL 模式 | 运算 | 输入通道分块 |
|---|---|---|
| 0 | 1×1、stride=2 的投影捷径，保存带符号的量化结果 | 2 批，每批 64 通道 |
| 1 | 3×3、stride=2 的主分支第一层卷积，重定标后做 ReLU | 2 批，每批 64 通道 |
| 2 | 3×3、stride=1 的主分支第二层卷积，重定标后加投影捷径，再做 ReLU | 4 批，每批 64 通道 |

同一个 `fpga_system_top_p7e_layer3_0_tile` 调用已验证的 PE、K Controller、同步 BRAM 和后处理模块。每个输出位置只在第一批清空累加，在最后一批后写出。TB 检查每批的累加结果，并把实际读回的 conv1 激活与带符号投影结果送给模式 2。提前对投影做 ReLU 会改变这张图的 6,955 个整数输出。

空间网格按 4×4 切片，尾块部分输出坐标越界。TB 给越界位置装载全零窗口与零捷径，验证其累加为零，同时检查由量化偏置决定的写回值。拼接时只纳入有效位置，整块输出恰好为 `14×14×256 = 50,176` 项。

## Vivado 仿真

把 `rtl/fpga_system_top_p7e_layer3_0_tile.sv` 加入 **Design Sources**，把下面两个 `.sv` 文件加入 **Simulation Sources**。单独做综合时，Design Top 选 `fpga_system_top_p7e_layer3_0_tile`。

| 顺序 | Simulation Top 和对应文件名 | 验收 |
|---|---|---|
| 短测 | `tb_fpga_system_top_p7e_layer3_0_smoke` | 左上角 `(0,0)` 与右下角 `(12,12)` 的两组最终 Tile。含前置卷积共 260 个 Tile，160 个有效最终输出。 |
| 整块 | `tb_fpga_system_top_p7e_layer3_0_block` | 三个阶段各 512 个 Tile，共 1,536 个；14,680,064 个 K-pair；50,176 个有效最终输出。 |

先关闭旧仿真，再在 Vivado Tcl Console 执行：

```tcl
set p7e_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sources_1 "$p7e_root/rtl/fpga_system_top_p7e_layer3_0_tile.sv"
add_files -fileset sim_1 [list "$p7e_root/tb/tb_fpga_system_top_p7e_layer3_0_block.sv" "$p7e_root/tb/tb_fpga_system_top_p7e_layer3_0_smoke.sv"]
set_property top tb_fpga_system_top_p7e_layer3_0_smoke [get_filesets sim_1]
launch_simulation
```

仿真窗口打开后执行 `run all`。短测通过后，关闭旧仿真，切换仿真顶层到 `tb_fpga_system_top_p7e_layer3_0_block`，再启动并执行 `run all`。

```text
PASS: P7-E layer3.0 smoke, 260 Tiles, 160/160 final INT8 outputs correct
PASS: P7-E layer3.0 full block, 1536 Tiles, 50176/50176 final INT8 outputs correct
```

默认从仓库的 `reference/p7e_layer3_0` 加载数据。如使用自定义仿真目录，可以在 XSim additional options 中指定 `-testplusarg P7E_LAYER30_DATA_DIR=<该目录的绝对路径>`。

从工程根目录重新生成：

```powershell
python reference/generate_p7e_layer3_0.py --checkpoint D:/resnetcnn/experiments/p7a_residual/assets/resnet18-f37072fd.pth
```

整张量卷积、五组分段前缀和、投影符号及尾块偏置参考已用独立的软件计算复核。新增 RTL 与两个仿真顶层均通过 slang 静态编译与层级展开。XSim 功能结果以实际运行日志为准。
