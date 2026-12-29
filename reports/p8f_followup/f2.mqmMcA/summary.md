# P8-F F2 上下游串联

实验版本 `11923fc+uncommitted` · F2 功能 PASS · F3 待运行

从 layer2.1 捕获回放 100,352 个值，随后在同次仿真中依次运行 layer3.0、layer3.1 C/C 和 layer4.0。两处交接均为 50,176 项实际 HWC 读回，全部匹配下游参考。三块共 3,328 个 Tile，末端 25,088 个 INT8 值逐项匹配。

| 区间 | 实测周期（拍） |
|---|---:|
| layer3.0 | 74,884,075 |
| layer3.0 → layer3.1 交接 | 25 |
| layer3.1 C/C | 48,618,479 |
| layer3.1 → layer4.0 交接 | 25 |
| layer4.0 | 60,613,099 |
| 首次启动到末次读回 | 184,115,703 |

layer3.1 两层的 `start→done` 累计 48,464,896 拍。相对历史独立 C/C，累计周期差为 0 拍，首启至末读周期差为 0 拍。交接间隔按同一仿真时钟测量，HWC 传递使用零时间循环。

[交接记录](chain/boundaries.csv) · [周期](chain/cycles.csv) · [layer3.1 逐 Tile](chain/tiles.csv) · [仿真日志](chain/sim.log) · [编译日志](chain/compile.log)
