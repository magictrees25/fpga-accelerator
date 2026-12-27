# P9C Smart ZYNQ SL V1.2 单 Tile DDR 联调

从 P9B 的提交 `ea111ca` 开始。P9B 实板结果目录为 `D:\resnetcnn\output\P9B_SmartSL`，其中 `outputs_normal.csv` 对应 8 个 Tile，`outputs_timeout.csv` 对应第二个 Tile 的超时用例。

## 构建与上板

使用 Vivado 2023.2 和 Python 3。新构建请选一个空目录。已有构建可直接运行第二条命令。

```powershell
& .\ps\smart_sl\build.ps1 -Stage p9c
& 'D:\resnetcnn\output\P9C_SmartSL\run.ps1'
```

上板前将 Smart 板设为 JTAG 启动，连接下载器并上电。脚本复位系统、加载一次比特流、初始化 PS7、检查 DDR 读写，再启动 ARM。两次计算之间保持 PL 运行。运行日志为 `jtag_p9c_*.log`，逐项对比表为 `outputs_p9c.csv`。

## 数据路径

- ARM 程序在 OCM `0x00010000` 运行，状态记录从 `0x00020000` 开始。
- JTAG 将 `p9c_input.bin` 写入 DDR `0x01000000`。文件依次包含两份 7×7×512 的 HWC 激活、通道 0～7 的卷积权重、128 项有符号残差和量化参数。
- ARM 在左上角 4×4 区域生成补零窗口，通过 `0x43C00064` 依次写入 18,432 个激活字、9,216 个权重字和 128 个残差字。每次启动前读回的接收计数应为 27,776。
- P8C 计算核完成 `layer4.0.conv2`。ARM 将两组 INT8 输出连续写回 DDR `0x01100000`。

## 通过条件

A 组使用 P7-G 的原始激活，B 组使用确定性生成的激活。权重、残差和量化参数相同。两组各 128 项均应匹配，预期 9 个位置的值发生变化。日志末尾应显示 `P9C HARDWARE PASS`。

DDR 配置依据 Smart ZYNQ SL V1.2 原理图第 3 页的 MT41K256M16TW-107，采用 PS7 的 4 Gbit、16 位 DDR3 配置，时钟 400 MHz。布线延迟使用 Vivado 默认值，启用写平衡、读门控和数据眼训练。实际初始化和训练结果由上板脚本检查。
