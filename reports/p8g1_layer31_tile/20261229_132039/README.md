# P8-G1 单 Tile 联合复用实测

**2×2 比 1×4 少写 2,048 字节，正好节省 2,048 拍。** 两组在同一次 XSim 行为仿真中依次运行。总周期从 47,329 降至 45,281，降幅为 4.327157%，加速比为 1.045229×。周期差全部来自 LOAD，其余四个阶段的周期差均为 0。

## 实验范围

2026-12-29，Vivado/XSim 2023.2，Vivado SW Build 4029153，器件 xc7a100tcsg324-1。工程位于 `D:/resnetcnn/experiments/p8f_tile/P8F`，分支 `P8G1`，基线提交 `b9ffd09`。运行时新增的 2×2 RTL、自检 Testbench 和独立 Tcl 入口均在工作树中。

两组共用 P7-F 的 `reference/p7f_layer3_1` 向量，仅测 `layer3.1.conv1` 左上角 `4×4×8` 输出 Tile，原点 (0,0)，通道 0–7。输入为 14×14×256 HWC，3×3 卷积，步长 1，补零 1。两组均采用模式 2、10 ns 时钟、64 通道一批和串行写入。计时从采到 start 的上升沿至 done 置位，排除复位、捷径预装和读回。

## 同次行为仿真的实测值

| 指标 | 1×4 | 2×2 | 1×4 减 2×2 |
|---|---:|---:|---:|
| 激活窗口 | 3×6×64 | 4×4×64 | 每次少 128 B |
| 装载确认 / 空确认 | 64 / 48 | 64 / 48 | 0 / 0 |
| 激活装载 / 权重装载 | 16 / 16 | 16 / 16 | 0 / 0 |
| 激活写入（B） | 18,432 | 16,384 | 2,048 |
| 其中几何补零（B） | 4,352 | 3,840 | 512 |
| 其中有效区域（B） | 14,080 | 12,544 | 1,536 |
| 权重写入（64 位字） | 9,216 | 9,216 | 0 |
| 双元素请求 / FEED | 18,432 / 18,432 | 18,432 / 18,432 | 0 / 0 |
| FEED 补零（B） | 5,888 | 5,888 | 0 |
| 前三批部分和 / 最终累加（INT32 项） | 384 / 128 | 384 / 128 | 0 / 0 |
| 后处理 / 同步读回（项） | 128 / 128 | 128 / 128 | 0 / 0 |
| LOAD（拍） | 27,777 | 25,729 | 2,048 |
| START_K（拍） | 64 | 64 | 0 |
| WAIT_K（拍） | 19,392 | 19,392 | 0 |
| SEND_POST（拍） | 16 | 16 | 0 |
| WAIT_POST（拍） | 80 | 80 | 0 |
| **start→done（拍）** | **47,329** | **45,281** | **2,048** |

每次装载少写 128 字节，16 次共少写 2,048 字节，激活写入降幅为 11.1111%。串行激活写口每拍写 1 字节，本次节省的拍数与少写的字节数相等。额外开销按写入差减周期差计算，为 0 拍。该结论限于本次单 Tile 和现有握手节拍。

## 复核与异常记录

- 两组各 64 段均通过调度和写入复核，逐段汇总与性能表一致。每组 128 项物理顺序读回均与 Golden 逐项相等，两组互比也一致。两组的五个阶段之和分别等于各自总周期。
- 预检模型预测 1×4 为 47,329 拍、2×2 为 45,281 拍。实测相对模型的五个阶段偏差均为 0 拍。
- 初次运行在基线首笔读回时触发 Testbench 误报。修正了同拍的 done 登记顺序，重新编译并运行。初次运行的日志保存在本地 `reports/p8g1_layer31_tile/20261229_132023/simulate.log`。
- 核对时运行目录的 `simulate.log` 为 0 字节。本次 PASS 来自 Vivado 会话 `vivado.log` 第 346–463 行的完整运行片段，包含编译、展开、XSim 输出和 `$finish`。Vivado 提示未自动找到 GCC，SystemVerilog 编译及静态展开均通过。

[本次 Vivado/XSim 日志](vivado_xsim.log) · [性能表](p8g1_tile_perf.csv) · [逐段记录](p8g1_segments.csv) · [读回记录](p8g1_readback.csv) · [Python 复核输出](check_results.txt)

## 运行与复核命令

```tcl
set repo {D:/resnetcnn/experiments/p8f_tile/P8F}
source [file join $repo verification setup_p8g1_layer31_tile.tcl]
launch_simulation -simset sim_p8g1_layer31_tile -mode behavioral
run all
```

```powershell
$repo = 'D:/resnetcnn/experiments/p8f_tile/P8F'
$check = 'D:/resnetcnn/experiments/p8g_tile/check_p8g1_tile.py'
python -B $check --reference "$repo/reference/p7f_layer3_1" --results "$repo/reports/p8g1_layer31_tile/20261229_132039"
```
