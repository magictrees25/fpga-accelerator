# P7-M　从实际 layer2.1 输出回放验证 layer3

本次仿真读取 P7-L 保存的 `p7l_layer2_1_dut.txt`。TB 逐项核对 `28×28×128` 个 INT8，再把读回值送到 `layer3.0` 的主支路和投影支路。`layer3.0` 完成后，TB 将本次 DUT 的实际 INT8 输出交给 `layer3.1`，作为主支路输入及恒等支路数据。

两个块均复用 `fpga_system_top_p7e_layer3_0_tile`。P7-E 和 P7-F 的 TB 增加了默认关闭的串联入口，既有单块和短测仍按各自默认参数使用原来的向量。

## Vivado

**Design Top** 为 `fpga_system_top_p7e_layer3_0_tile`。
**Simulation Top** 为 `tb_fpga_system_top_p7m_layer3_replay`。

关闭当前仿真后，向 Simulation Sources 添加新的回放 TB：

```tcl
set p7m_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sim_1 "$p7m_root/tb/tb_fpga_system_top_p7m_layer3_replay.sv"
set_property top tb_fpga_system_top_p7m_layer3_replay [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
```

加载后执行 `run all`。

| 预期计数 | 数量 |
| --- | ---: |
| 回放的实际 `layer2.1` 样本 | 100,352 |
| `layer3.0` Tile（含投影） | 1,536 |
| `layer3.0 → layer3.1` 实际交接样本 | 50,176 |
| `layer3.1` Tile | 1,024 |
| 最终 `layer3.1` INT8 输出 | 50,176 |

```text
PASS: P7-M layer3.0 -> layer3.1 replay, 2560 tiles, 50176/50176 final INT8 outputs correct
```

默认从 `fpga_ai_accelerator.xpr` 同级目录读入 `p7l_layer2_1_dut.txt`。通过后在同一目录生成 `p7m_layer3_1_dut.txt`，供 `layer4.0` 使用。可以用 `+P7L_LAYER2_CAPTURE=<文件>` 和 `+P7M_LAYER3_CAPTURE=<文件>` 指定不同的路径。

## 参考数据

参考向量由 P7-L 的整数链生成，输入边界、两层中间激活和两个块的输出与 P7-D 整网参考逐项一致。可用同一 checkpoint 重新生成：

```powershell
python reference/generate_p7m_layer3.py --checkpoint D:/resnetcnn/experiments/p7a_residual/assets/resnet18-f37072fd.pth
```

交付前已核对 P7-L 实际文件的全部 100,352 个值，并用软件独立复核 250,880 项 INT32 累加、250,880 项后处理输出、11 组通道分块部分和及 5 组尾部向量。回放、单独整块和短测入口已通过静态展开。Vivado 回放仿真待运行。
