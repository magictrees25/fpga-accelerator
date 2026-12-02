# P7-J　ResNet18 图像入口与 layer1.0 交接验证

同一张验收图像经软件裁剪、归一化和量化为 `224×224×3` HWC INT8。仿真从这组输入开始，复用已通过的 P=1 7×7 卷积 Tile，输出 `112×112×64` INT32。RTL 加入折叠 BN 偏置、Q24 重定标、ReLU 和 MaxPool，最终得到 `56×56×64` INT8 特征图。输入、ReLU、池化和 `layer1.0.conv1` 的软件向量逐项匹配 P7-D 的整网整数参考。

| 环节 | 配置 | 数据来源 |
| --- | --- | --- |
| Stem 卷积 | 7×7，stride 2，padding 3，K=147 | 量化 RGB，越界补零 |
| 重定标和 ReLU | 通道独立偏置及 Q24 乘数 | 卷积 BRAM 实际 INT32 读回 |
| MaxPool | 3×3，stride 2，padding 1 | TB 用 DUT 的实际 INT8 读回组成窗口，越界填 -128 |
| `layer1.0.conv1` 交接 | 3×3，stride 1，padding 1 | TB 把实际 MaxPool 输出装入已有 P7 残差 Tile 环境 |

TB 负责 Tile 调度、窗口地址和全局拼接。两个交接 Tile 分别位于左上角 `(0,0)` 的通道 0～7 和右下角 `(48,48)` 的通道 56～63。短测计算两处所需的 Stem 和 MaxPool 区域。整层测试计算整个 Stem 并验证同样的两处交接。

## Vivado

**Design Top** 为 `fpga_system_top_p7j_stem_tile`。两个 TB 加入 **Simulation Sources**。关闭当前仿真后，在 Tcl Console 执行：

```tcl
set p7j_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sources_1 "$p7j_root/rtl/fpga_system_top_p7j_stem_tile.sv"
add_files -fileset sim_1 [list "$p7j_root/tb/tb_fpga_system_top_p7j_stem.sv" "$p7j_root/tb/tb_fpga_system_top_p7j_stem_smoke.sv"]
set_property top tb_fpga_system_top_p7j_stem_smoke [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
```

加载后执行 `run all`。短测通过后切换整层：

```tcl
close_sim
set_property top tb_fpga_system_top_p7j_stem [get_filesets sim_1]
launch_simulation
```

再次执行 `run all`。

| 预期计数 | 短测 | 整层 Stem |
| --- | ---: | ---: |
| Stem Tile | 144 | 1,568 |
| Stem K FEED 周期 | 1,354,752 | 14,751,744 |
| K144～146 尾部 FEED | 27,648 | 301,056 |
| 每项检查 INT32 卷积和 INT8 ReLU | 73,728 | 802,816 |
| INT8 MaxPool | 10,368 | 200,704 |
| 每项检查 `layer1.0.conv1` INT32 和 INT8 | 1,024 | 1,024 |

```text
PASS: P7-J stem smoke=1, 144 tiles, 73728 Conv/ReLU, 10368 MaxPool, 1024 layer1.0.conv1 bridge outputs correct
PASS: P7-J stem smoke=0, 1568 tiles, 802816 Conv/ReLU, 200704 MaxPool, 1024 layer1.0.conv1 bridge outputs correct
```

使用同一权重和图像可重建 `reference/p7j_stem/`：

```powershell
python reference/generate_p7j_stem.py --cache D:/resnetcnn/experiments/p7a_residual/assets
```

TB 支持 `+P7J_STEM_DATA_DIR=<目录>`。交付前已通过静态展开，工具报告旧 P=1 阵列的 `clear_pipe` 端口未连接警告。Vivado 仿真待运行。
