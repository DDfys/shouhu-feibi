# 守护菲比

Godot 4.7.2 + GDScript 2D 塔防 / 英雄经营游戏。

## 第一次接手看这里

**→ [docs/交接.md](docs/交接.md)** ← 项目交接文档（怎么跑、怎么验、未完成清单、血泪教训）

## 30 秒跑起来

```powershell
$G = 'D:\Godot\Godot_v4.7.2-stable_win64_console.exe'
$P = 'D:\AI\aaa02\守护菲比'

& $G --path $P                                                    # 跑游戏
& $G --headless --path $P --quit-after 880000 res://tests/selfcheck_scene.tscn   # 自检（约 2 分钟）
& $G --headless --path $P --check-only --script res://scripts/xxx.gd            # 单文件语法闸（3 秒）
```

自检看到 `SELFCHECK_RESULT = {..., "verdict": "PASS"}` 就是全绿。

## 文档

| 文档 | 内容 |
|---|---|
| [docs/交接.md](docs/交接.md) | **★ 交接总纲**（先读这个） |
| [docs/DESIGN.md](docs/DESIGN.md) | 设计文档 |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | 架构文档 |
| [docs/HANDOFF.md](docs/HANDOFF.md) | 速查表 514 条（改东西前搜一下） |
| [docs/性能与寻路方案.md](docs/性能与寻路方案.md) | 搁置的性能报告 |

## 调试键

`F1` 生成 1 怪 · `F2` 生成 50 怪 · `F3` 生成 1 英雄 · `F4` 清空我方 · `F6` 显示碰撞体积
HUD 顶栏还有「+99999 金币」调试按钮。

## 开源协议

本项目以 [MIT](LICENSE) 协议开源。
