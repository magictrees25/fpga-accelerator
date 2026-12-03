# P8-B　重定标与残差后处理流水化

P8-A 的 `layer4` Tile 在 `xc7a100tcsg324-1`、100 MHz、OOC 布线后 WNS 为 −4.132 ns。最差建立路径落在 `requant_branch_p7b`，从乘积计算后的寄存器一侧到溢出结果寄存器，共 42 级逻辑，延迟 14.127 ns。

P8-B 将后处理拆成五级。

| 级 | 操作 |
| ---: | --- |
| 1 | INT32 累加值加折叠 BN 偏置 |
| 2 | 乘 Q24 重定标乘数 |
| 3 | 按符号舍入，正负半值均远离零 |
| 4 | 加入可选的 INT32 shortcut |
| 5 | 按模式饱和到 [0,127] 或输出带溢出标记的 INT32 |

舍入从乘积高位取得向下取整商，用低 24 位和符号判断是否加一。由此缩短原本经过取绝对值、加半值和恢复符号的进位路径。新模块每拍可接受一项结果。现有 Tile 等待后处理有效再推进输出位置，因此每个输出位置多 3 拍，16 个位置共多 48 拍。

设计顶层为 `fpga_system_top_p7g_layer4_0_tile`。在参数 `PIPELINED_POST=1` 时启用新模块 `requant_branch_p8b`。原 P7 验证入口使用默认参数。

## 功能验证

关闭当前仿真后，在 Vivado Tcl Console 添加文件并先运行后处理测试：

```tcl
set p8b_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sources_1 "$p8b_root/rtl/requant_branch_p8b.sv"
add_files -fileset sim_1 [list "$p8b_root/tb/tb_p8b_requant_pipeline.sv" "$p8b_root/tb/tb_fpga_system_top_p8b_layer4_0_smoke.sv"]
set_property top tb_p8b_requant_pipeline [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
```

加载后执行 `run all`。预期通过 2,072 个数据项，覆盖五级时序、正负半值、饱和、溢出、连续输入、气泡和复位清空。

然后在 Tcl Console 切换到 Tile 短测：

```tcl
close_sim
set_property top tb_fpga_system_top_p8b_layer4_0_smoke [get_filesets sim_1]
launch_simulation
```

加载后执行 `run all`。日志开头会显示启用 P8-B 流水线，后面的 P7-G 检查应通过 260 个 Tile、200 个最终 INT8 输出。

## OOC 复测

在工程终端 PowerShell 执行：

```powershell
Set-Location 'D:/resnetcnn/experiments/p8b_post_pipeline'
& 'D:/Xilinx/Vivado/2023.2/bin/vivado.bat' -mode batch -source 'D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main/verification/p8b_layer4_tile_ooc.tcl'
```

脚本使用与 P8-A 相同的器件、时钟约束和实现步骤，并在综合时指定 `PIPELINED_POST=1`。结果写入 `reports/P8B_layer4_ooc_*` 新目录。用 `routed_timing.rpt` 核对 WNS、TNS、保持时序，用 `setup_paths.rpt` 查看当前瓶颈，用 `routed_utilization.rpt` 对照 LUT、FF、BRAM 和 DSP。

交付前已通过新旧入口的静态展开。软件位精确检查覆盖 120,668 个直接测试值和两套各 75,264 个完整 `layer4.0` 输出。Vivado 仿真和布局布线待运行。
