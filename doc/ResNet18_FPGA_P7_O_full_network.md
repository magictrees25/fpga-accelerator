# P7-O　ResNet18 单次整网仿真验收

同一次 XSim 仿真从 `224×224×3` 的 HWC INT8 量化图像开始，依次运行 Stem、8 个残差块和分类头。TB 将各段实际 RTL 输出按 HWC 顺序交给下一段，并在边界逐项对照同一图像的整数参考。既有子 TB 继续核查卷积、重定标、残差加法、池化、全连接以及 Top-1/Top-5。整网运行由 TB 调度多个现有 DUT 实例。

## Vivado

**Simulation Top** 为 `tb_fpga_system_top_p7o_full_network`。单独综合时使用对应计算模块的 Design Top，本次仿真使用工程现有 Design Sources。关闭当前仿真后，在 Tcl Console 执行：

```tcl
set p7o_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sim_1 "$p7o_root/tb/tb_fpga_system_top_p7o_full_network.sv"
set_property top tb_fpga_system_top_p7o_full_network [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
```

加载后执行 `run all`。P7-K、P7-L、P7-M、P7-N 四段既有仿真的实际运行时间合计约 3 小时 36 分钟，可作为预计耗时的参考。整网联跑会输出卷积阶段和八处模块交接的进度，实际耗时以这次 Vivado 运行结果为准。

| 检查项 | 预期计数 |
| --- | ---: |
| Stem 卷积 Tile | 1,568 |
| `layer1.0 → layer1.1` 四层卷积 Tile | 1,568 |
| `layer2.0 → layer2.1` 卷积及投影 Tile | 3,920 |
| `layer3.0 → layer3.1` 卷积及投影 Tile | 2,560 |
| `layer4.0 → layer4.1` 卷积及投影 Tile | 1,280 |
| 模块间实际数据交接 | 8 次，共 752,640 个 INT8 值 |
| GAP | 512 个值 |
| FC | 125 个类别组，合计 1,000 个有符号 INT32 logits |

```text
PASS: P7-O ResNet18 full chain, 10896 convolution tiles, 8 live handoffs, 1000/1000 logits, Top-1/Top-5 correct
```

预期 Top-1 类别 258（Samoyed），INT32 logit 为 32453，Top-5 类别编号依次为 258、279、270、259、257。

通过后，`p7o_logits_dut.txt` 默认保存到 `fpga_ai_accelerator.xpr` 同级目录，也可用 `+P7O_LOGITS_FILE=<路径>` 指定输出文件。文件按类别 0～999 保存 8 位十六进制有符号 INT32。在整个联跑过程中，各段中间激活由运行中的 DUT 提供，参考文件用于比对。

交付前已确认八个边界的上下游参考值及最终 logits 与 P7-D 整网参考一致。静态展开通过，旧 P=1 阵列仍报告 `clear_pipe` 未连接告警。Vivado 整网仿真待运行。
