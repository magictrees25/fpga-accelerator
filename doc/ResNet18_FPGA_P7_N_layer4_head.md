# P7-N　从实际 layer3.1 输出回放至分类结果

仿真使用 P7-M 保存的 `p7m_layer3_1_dut.txt`。TB 核对全部 `14×14×256` 个输入后启动 `layer4.0`。随后把本次 `layer4.0` 的实际读回交给 `layer4.1`，再把本次 `layer4.1` 的实际读回交给 GAP 和 FC。所有边界按 HWC 顺序传递。

P7-G、P7-H 和 P7-I 的 TB 通过默认关闭的串联参数复用。仿真使用两个残差块 DUT 实例和一个分类头 DUT，TB 负责 Tile 调度和层间数据搬运。可单独综合的 Design Top 分别为 `fpga_system_top_p7g_layer4_0_tile` 和 `fpga_system_top_p7i_classification_head`。

## Vivado

**Simulation Top** 为 `tb_fpga_system_top_p7n_layer4_head_replay`。关闭当前仿真后，在 Tcl Console 执行：

```tcl
set p7n_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sim_1 "$p7n_root/tb/tb_fpga_system_top_p7n_layer4_head_replay.sv"
set_property top tb_fpga_system_top_p7n_layer4_head_replay [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
```

加载后执行 `run all`。

| 预期计数 | 数量 |
| --- | ---: |
| 从 P7-M 回放的实际 INT8 样本 | 50,176 |
| `layer4.0` Tile（含投影） | 768 |
| `layer4.1` Tile | 512 |
| 每处实际交接的 `7×7×512` INT8 样本 | 25,088 |
| GAP 输出 | 512 |
| FC 有符号 INT32 logits | 1,000 |

```text
PASS: P7-N layer4.0 -> layer4.1 -> GAP + FC, 1280 tiles, 1000/1000 logits, Top-1/Top-5 correct
```

| 排名 | 类别 ID | 类别 | 预期 INT32 logit |
| ---: | ---: | --- | ---: |
| 1 | 258 | Samoyed | 32453 |
| 2 | 279 | Arctic fox | 26301 |
| 3 | 270 | white wolf | 26086 |
| 4 | 259 | Pomeranian | 22493 |
| 5 | 257 | Great Pyrenees | 21858 |

默认从 `fpga_ai_accelerator.xpr` 同级目录读入 `p7m_layer3_1_dut.txt`，也可用 `+P7M_LAYER3_CAPTURE=<文件>` 指定。验收通过后，在同一目录写出 `p7n_layer4_1_dut.txt` 和 `p7n_logits_dut.txt`。logits 以每行 8 位十六进制保存，按类别 0～999 排列。

## 参考数据

参考向量沿用 P7-M 的整数输入链。两块卷积、GAP、FC 和 Top-5 均与 P7-D 整网整数参考逐项一致。用本地 checkpoint 可重建：

```powershell
python reference/generate_p7n_layer4_head.py --checkpoint D:/resnetcnn/experiments/p7a_residual/assets/resnet18-f37072fd.pth
```

软件已独立复核 125,440 项卷积累加与后处理值、27 组 C 分块部分和、512 个池化值和 1,000 个分类分数。新入口、原单块和分类头入口已通过静态展开。P7-N 的实际 Vivado 仿真待运行。
