# P9D Smart ZYNQ SL 全层调度

P9D 在 P9C 的 DDR 读写路径上运行 `layer4.0.conv2`。ARM 从 DDR 读取 P7-G 的 `conv1` 输出、投影残差、权重及量化参数，按 Tile 装载 P8C 计算核，再将有效结果拼回 DDR。P9C 实板记录保存在 `D:\resnetcnn\output\P9C_SmartSL`。

## 构建与上板

在 P9D 工作树根目录使用 Vivado 2023.2 和 Python 3 构建。默认目录为 `D:\resnetcnn\output\P9D_SmartSL`，重复构建时用 `-OutputDir` 指定新的空目录。

```powershell
& .\ps\smart_sl\build.ps1 -Stage p9d
```

已有构建可直接运行。Smart 板设为 JTAG 启动，下载器接好并上电后，在 PowerShell 运行以下命令。

```powershell
& 'D:\resnetcnn\output\P9D_SmartSL\run.ps1' -Case both
```

`both` 先跑 `smoke`，通过后再跑 `full`。可单独指定任一用例。每个用例只在开始时复位和下载一次。脚本定期暂停 ARM 读取 OCM 进度，任务未结束就继续执行，等待上限为 300 秒。

| 用例 | 启动和完成次数 | 读回总数 | 有效输出 | 边界输出 |
| --- | --- | --- | --- | --- |
| smoke | 8 | 1,024 | 784 | 240 |
| full | 256 | 32,768 | 25,088 | 7,680 |

`smoke` 沿用 P9B 的 8 个 Tile，覆盖通道 0～7 和 504～511。其余 24,304 个位置应保留初始值 `0x80`。全层按左上、右上、左下、右下四个空间块遍历，每块计算 64 组通道。两种用例都要求有效值和边界值全部匹配。

## 文件与地址

- `p9d_input.bin` 位于 DDR `0x01000000`，共 2,488,832 字节。顺序为 7×7×512 的 HWC 激活、9×512×512 的权重、7×7×512 的有符号 INT32 残差、512 项偏置及 512 项量化乘数。
- 每个 Tile 向 `0x43C00064` 写入 27,776 个 32 位字。输入窗口按 3×3 补零规则生成。越界输出对应的整块窗口和残差都置零。
- `0x43C00068` 的低 16 位记录启动次数，高 16 位记录完成次数。`0x43C00060` 的高 16 位记录结果读取次数。状态报告位于 OCM `0x00020000`。
- DDR `0x01400000` 保存 25,088 字节的 HWC 输出。ARM 用 `output.mem` 检查有效输出，用 `tail.mem` 检查边界输出。JTAG 回读 DDR 并和 `p9d_expected.bin` 逐项比较。
- 运行目录下的 `jtag_p9d_*.log` 记录实板状态，`ddr_smoke.bin` 和 `ddr_full.bin` 保存原始输出，`outputs_smoke.csv` 和 `outputs_full.csv` 列出各有效位置的参考值与实测值。
