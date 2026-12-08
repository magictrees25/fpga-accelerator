# P8-B　重定标与残差后处理流水化

## 当前进度（2026-12-07）

P7-O 已完成一张 `224×224×3` INT8 图像的 ResNet-18 整网 RTL 仿真。10,896 个卷积 Tile 依次运行，各阶段完成 8 次实际数据交接，**1,000/1,000 个 INT32 类别分数**与整数参考一致。Top-1 类别编号为 258，Top-5 为 258、279、270、259、257。 [P7-O 整网仿真纪要](../reports/P7_O_2026-12-03_103036/summary.txt)

P8-B 五级后处理流水线已完成 `layer4.0` **完整残差块功能与周期对照**，同一 Tile 在 Artix-7 上完成布局布线并通过 **100 MHz 内部时序检查**。P8-A 和 P8-B 的 25,088 个最终输出均正确。P8-B 整块多 36,864 拍，较 P8-A 增加约 0.0493%。整网功能结果来自 P7-O，P8-B 的验证范围是 `layer4.0`。

- 卷积硬件的基线是 P=1 的 8×8 PE 版本。P=2、共享存储和跨输入通道分块累加已在后续阶段验证。本页的后处理对照以 P8-A 的 `layer4.0` Tile 为基线。
- MaxPool 的窗口取最大值由 RTL 完成，窗口由 Testbench 组织。GAP 与全连接也由 RTL 完成，输出 1,000 个有符号 INT32 类别分数。Top-1 / Top-5 排名和整网层间数据交接目前由 Testbench 完成。
- PS 软件与板级集成属于部署阶段。采用 Zynq PS+PL 部署时，PS 软件负责准备输入和权重、启动加速器、协调层间搬运并读回类别分数。目前的验证以 RTL 仿真和 Tile 级独立实现为准。

## 流水线设计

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

- **短测** `tb_fpga_system_top_p8b_layer4_0_smoke` 已通过。260 个 Tile 完成，200/200 个最终 INT8 输出正确。
- **完整残差块** `tb_fpga_system_top_p8b_layer4_0_full` 已通过。投影分支和主分支的两层卷积各运行 256 个 Tile，合计 768 个 Tile。最终 **25,088/25,088** 个 INT8 输出正确，XSim 实际耗时 **14 分 03 秒**。日志起始行确认启用了五级流水线。 [完整残差块仿真日志](../reports/P8B_layer4_full_20261203_115334_22692/simulate.log)

交付前还通过了新旧入口的静态展开。软件位精确检查覆盖 120,668 个直接测试值，以及两套各 75,264 个 `layer4.0` 输出。

### 复跑完整残差块

在仓库根目录的 Windows PowerShell 运行下面这条命令。脚本会显式编译完整块 Testbench，运行 XSim，并把日志保存到 `reports/P8B_layer4_full_*`。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './verification/run_p8b_layer4_0_full.ps1'
```

### 周期对照实验

在仓库根目录的 Windows PowerShell 运行以下命令。脚本用同一组输入、权重、参考输出和 Tile 调度，依次运行 P8-A（`PIPELINED_POST=0`）与 P8-B（`PIPELINED_POST=1`）。两版均需通过原有的 25,088 个最终 INT8 输出检查。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File './verification/run_p8b_layer4_0_full.ps1' -Compare
```

记录目录为 `reports/P8AB_layer4_full_*`。`tiles_a.csv` 与 `tiles_b.csv` 保存各版原始周期，`tile_cycle_comparison.csv` 按相同 Tile 坐标逐项对照，`cycle_summary.csv` 汇总投影分支、两层卷积及整块周期。单个 Tile 从接受 `start` 的时钟沿计到 `done` 拉高的时钟沿，包含当前 Testbench 的加载等待。整块从首个 `start` 计到末个 Tile 最后一次输出读回对应的时钟沿，包含相邻 Tile 之间的准备和读回开销。

对照的验收值由 RTL 推导。每个 Tile 有 16 个输出位置，每个位置的后处理多 3 拍，预期每 Tile 多 **48 拍**，768 个 Tile 共多 **36,864 拍**。脚本会用仿真周期验证这两个差值。该实验的周期和本页的独立布线时序分别对应各自的测量条件。

#### 2026-12-07 仿真结果

两版均完成 768 个 Tile，最终 INT8 输出均为 **25,088/25,088** 正确。按坐标逐一对照，768 个 Tile 的周期差全部为 +48 拍。

| 周期指标（拍） | P8-A | P8-B | B − A |
| --- | ---: | ---: | ---: |
| 投影分支 256 个 Tile 周期之和 | 2,928,896 | 2,941,184 | +12,288 |
| 第一层卷积 256 个 Tile 周期之和 | 23,900,416 | 23,912,704 | +12,288 |
| 第二层卷积 256 个 Tile 周期之和 | 47,788,288 | 47,800,576 | +12,288 |
| 全部 768 个 Tile 周期之和 | 74,617,600 | 74,654,464 | +36,864 |
| 整块首启到末次读回 | 74,732,011 | 74,768,875 | +36,864 |

整块仿真周期增加 **0.0493%**。在 10 ns 仿真时钟下，新增周期对应 **0.36864 ms**。100 MHz 的布线后时序通过结果来自 P8-B 的 Tile 独立实现。 [周期汇总 CSV](../reports/P8AB_layer4_full_20261207_152933_27396/cycle_summary.csv) · [逐 Tile CSV](../reports/P8AB_layer4_full_20261207_152933_27396/tile_cycle_comparison.csv) · [P8-A 仿真日志](../reports/P8AB_layer4_full_20261207_152933_27396/simulate_a.log) · [P8-B 仿真日志](../reports/P8AB_layer4_full_20261207_152933_27396/simulate_b.log)

### 复跑后处理单元和短测

关闭当前仿真后，在 Vivado Tcl Console 添加文件并选择后处理单元测试。

```tcl
set p8b_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sources_1 "$p8b_root/rtl/requant_branch_p8b.sv"
add_files -fileset sim_1 [list "$p8b_root/tb/tb_p8b_requant_pipeline.sv" "$p8b_root/tb/tb_fpga_system_top_p8b_layer4_0_smoke.sv"]
set_property top tb_p8b_requant_pipeline [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
```

加载后执行 `run all`。预期通过 2,072 个数据项，覆盖五级时序、正负半值、饱和、溢出、连续输入、气泡和复位清空。

然后在 Tcl Console 切换到 Tile 短测。

```tcl
close_sim
set_property top tb_fpga_system_top_p8b_layer4_0_smoke [get_filesets sim_1]
launch_simulation
```

加载后执行 `run all`。日志开头会显示已启用 P8-B 流水线，随后沿用 P7-G 检查的输出格式。

## 布线后时序与资源

两版都使用 `xc7a100tcsg324-1`、同一个 `layer4.0` Tile 顶层和 10 ns 时钟约束做独立实现（OOC）。

| 指标 | P8-A | P8-B |
| --- | ---: | ---: |
| 建立时序余量 WNS | −4.132 ns | **+0.625 ns** |
| 建立时序总负余量 TNS | −3,752.028 ns | **0 ns** |
| 建立时序违例端点 | 2,846 | **0** |
| 保持时序余量 WHS | +0.091 ns | +0.094 ns |
| 最慢路径的数据延迟 | 14.127 ns | 9.353 ns |
| LUT | 9,610 | 7,995 |
| FF | 6,552 | 7,304 |
| DSP | 96 | 96 |
| BRAM Tile | 7 | 7 |

WNS 改善 **4.757 ns**。P8-B 布线后的 LUT 减少约 16.8%，FF 增加约 11.5%，新的最慢路径在重定标乘法级。 [P8-A 时序](../reports/P8A_layer4_ooc_20261203_105256_14320/routed_timing.rpt) · [P8-A 资源](../reports/P8A_layer4_ooc_20261203_105256_14320/routed_utilization.rpt) · [P8-B 时序](../reports/P8B_layer4_ooc_20261203_113635_21544/routed_timing.rpt) · [P8-B 资源](../reports/P8B_layer4_ooc_20261203_113635_21544/routed_utilization.rpt) · [P8-B 关键路径](../reports/P8B_layer4_ooc_20261203_113635_21544/setup_paths.rpt)

### 复跑布局布线

在仓库根目录的 Windows PowerShell 执行。

```powershell
& 'D:/Xilinx/Vivado/2023.2/bin/vivado.bat' -mode batch -source './verification/p8b_layer4_tile_ooc.tcl'
```

脚本使用与 P8-A 相同的器件、时钟约束和实现步骤，并在综合时指定 `PIPELINED_POST=1`。结果写入 `reports/P8B_layer4_ooc_*` 新目录。用 `routed_timing.rpt` 核对 WNS、TNS、保持时序，用 `setup_paths.rpt` 查看当前瓶颈，用 `routed_utilization.rpt` 对照 LUT、FF、BRAM 和 DSP。
