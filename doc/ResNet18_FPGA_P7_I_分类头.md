# P7-I　ResNet18 分类头验证

P7-I 将 P7-H 已核对的 `layer4.1` 输出接入独立分类头。输入是 HWC 排列的 7×7×512 个 ReLU INT8 激活。硬件依次完成全局平均池化和 FC，输出 1,000 个共享量化尺度的有符号 INT32 logits。验证以 P7-H 输出快照为入口，由 TB 从 DUT 的 logits 计算 Top-1 和 Top-5，同分时先取较低的类别编号。

## 数据与计算

- GAP 同时维护 512 个通道的和。每个通道累计 49 项，用整数公式 `(sum + 24) / 49` 四舍五入，再把结果写入供 FC 读取的双 bank BRAM。
- FC 复用现有 P=2 K 控制器和 8×8 PE 阵列。1,000 个类别分成 125 组，每组 8 个类别，共用一份 512 维激活。
- 每组按输入通道装入 512 个 64 位权重字。字内低字节对应本组第一个类别。权重 BRAM 在类别组之间复用，TB 每组发送偏置和 Q24 重定标乘数。
- FC 使用有符号 INT8 权重和 INT32 累加。加偏置并按 Q24 重定标后保留完整 INT32 分数。TB 检查权重地址及两个 bank 的成对读取、每个原始累加结果、logits 次序及输出暂停期间的数据保持。

两个用例连续运行，中间共享同一次复位。第一帧使用 P7-H 快照。第二帧包含 0、127，以及通道和恰好为 24 和 25 的样本，检验舍入边界，并覆盖超出 INT16 范围的正负分数。每帧应有 512 个池化值、125 个类别组、64,000 个权重字、32,000 个 K 对和 1,000 个 logits。

本次验证覆盖从 P7-H 快照到分类结果的路径。整网串联时，需用同一输入链生成参考和 DUT 数据。P7-D 的整网快照用于提供量化尺度，当前输入取自 P7-H。

## Vivado 操作

综合时的 **Design Top** 是 `fpga_system_top_p7i_classification_head`。
**Simulation Top** 是 `tb_fpga_system_top_p7i_classification_head`。

关闭当前仿真后，在 Tcl Console 执行：

```tcl
set p7i_root {D:/2026PRJ/fpga-ai-accelerator-main/fpga-ai-accelerator-main}
add_files -fileset sources_1 "$p7i_root/rtl/fpga_system_top_p7i_classification_head.sv"
add_files -fileset sim_1 "$p7i_root/tb/tb_fpga_system_top_p7i_classification_head.sv"
set_property top tb_fpga_system_top_p7i_classification_head [get_filesets sim_1]
update_compile_order -fileset sim_1
launch_simulation
```

加载后执行 `run all`。预期第一帧的 Top-5 为：

| 排名 | 类别 ID | 类别 | INT32 logit |
| ---: | ---: | --- | ---: |
| 1 | 258 | Samoyed | 32623 |
| 2 | 279 | Arctic fox | 26977 |
| 3 | 270 | white wolf | 26426 |
| 4 | 259 | Pomeranian | 23244 |
| 5 | 248 | Eskimo dog | 21614 |

```text
PASS: P7-I GAP + FC, 2/2 frames, 1024/1024 pooled values, 2000/2000 INT32 logits, Top-1/Top-5 correct
```

向量目录为 `reference/p7i_classification_head/`，也可用 `+P7I_HEAD_DATA_DIR=<目录>` 指定。使用同一 checkpoint 可重新生成：

```powershell
python reference/generate_p7i_classification_head.py --checkpoint D:/resnetcnn/experiments/p7a_residual/assets/resnet18-f37072fd.pth
```

交付前已通过静态展开，软件也已独立复核两帧的池化、FC 和排名。Vivado 仿真和综合待执行。
