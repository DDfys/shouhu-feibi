# 第十二步最终共识（归档·精简版）

> **来源**：多轮讨论形成的《第十二步前最终确认文档》（原稿 414 行，存于本机桌面）。
> **性质**：精简归档。已写进 DESIGN / ARCHITECTURE / HANDOFF 的内容只留结论 + 落点指针，不重复正文；
> 只有那三份文档没有的细节（决策表、测试清单、确认清单）保留原文。
> **归档日期**：2026-10-10

---

## 一、dsh 额外做的 8 件事

全部认可、全部保留，无需否决。
其中「第十二步附带的数据重构」必须和第十二步一起做，否则 `CardEffect` 的枚举会与 DESIGN 冲突。

---

## 二、关键决策速查

### 1. 复活时间（旧的 5 秒 / 10 秒之争作废）

| 情形 | 结果 |
|---|---|
| 有基地（自己或队友） | 死亡后 **5 秒**在基地自动复活，无惩罚 |
| 无基地，但有复活技能/道具 | 消耗后立即复活 |
| 都没有 | 进入 **WAITING**（非终态，可被救援） |

**不存在「英雄个人 10 秒复活时间」。** 10 秒是**全员最后救援窗口**，两回事。

### 2. 命名修正

| 旧名 | 新名 | 含义 |
|---|---|---|
| `is_in_rpg_mode` | `playstyle` | 枚举：RPG / RTS，玩家选的流派 |
| （新增） | `is_in_ranger_mode` | bool，基地被毁后进入游侠模式 |

### 3. 六个待确认问题的最终答案

| # | 问题 | 结论 |
|---|---|---|
| ② | 固定加成是否也分桶 | **不分桶**，合成一个加法池；分桶只对百分比有意义 |
| ③ | `StatType` 是否统一到 StatBlock | **必须统一**，只在 StatBlock 定义一次、CardEffect 引用；顺手做 `ALL_UNITS` 重构 |
| ④ | HeroData 加 `primary_attr` | 加。三属性各自效果都生效，只有「每点 +1 攻击」归主属性 |
| 新1 | 攻速上限 | **5 次/秒** |
| 新2 | 同名卡重复持有的成长是否叠加 | **叠**。台账每条带 `source_uid` 精确区分；进化/移除时删除对应那一条 |
| 新3 | 经验曲线数值 | `exp_to_next = ceil(xp_base × pow(level, xp_growth))`（**整数**）；`xp_base = 100`、`xp_growth = 1.5`；1 级起始经验 0；20 级满后不再累加（满级时 `exp_to_next()` 返回 **0**） |

---

## 三、CardEffect 子类结构（第一批产出）

```text
CardEffect（基类）
├── target_scope      TEAM / SELF
├── target_type       ALL_UNITS / HERO / SOLDIER / TOWER / BASE
├── target_unit_id    可选，精确指定某个单位（如 "xiaoyan"）
└── description
    │
    ├── StatModifierEffect    stat_type、value_type、value
    └── GrowthEffect          growth_stat_type、growth_value、growth_retroactive
```

---

## 四、测试清单（第三批，逐条跑）

1. 移除一张成长卡后属性不掉
2. `target_type = TOWER` 的卡不影响英雄
3. `is_occupying = false` 的卡照样生效
4. 一次加巨量经验连升多级，且 20 级上限后不再涨
5. 两个英雄各吃一张卡，验证只影响对应目标
6. 替换英雄，验证等级/经验/技能点/台账全部继承
7. 模拟基地被毁进入游侠模式，仍能抽卡
8. 模拟全员 WAITING，验证救援窗口启动；窗口内救回一人，验证窗口取消
9. 模拟全员 WAITING，窗口超时，验证 game_over

---

## 五、内容落点对照（哪条决定写进了哪一节）

| 内容 | 落点 |
|---|---|
| 复活/状态机/救援窗口/30波结算/作废旧规则 | DESIGN 五 |
| 多玩家、多基地、游侠模式 | DESIGN 六 |
| 天赋卡三维度 / 怪物目标分配 | DESIGN 二.5 / 四.2 |
| 目录树 / 三个 Autoload / 多玩家架构 | ARCHITECTURE 一 / 二 / 六 |
| 联机友好架构 + 5 个选型记录 | ARCHITECTURE 七 |
| 数据归属原则 | ARCHITECTURE 八 |
| HeroProgress 字段 | ARCHITECTURE 九 |
| 状态机、计数器、Timer、统一信号、Host 权威、性能预算 | ARCHITECTURE 十 §1~§6 |
| 碰撞层编号 / EventBus 信号（含 7 个新增） | ARCHITECTURE 十一 / 十二 |
| 第十二步三批节奏 + 测试清单 | HANDOFF 四 |
| 战斗层规则（状态机摘要、游侠模式、已作废规则） | HANDOFF 五 |

---

## 六、最终确认清单（15 项，均已落文档）

- [x] 两处遗留矛盾已解决（复活时间、`is_in_rpg_mode` 改名）
- [x] 6 个待确认问题已回答
- [x] 天赋卡作用对象三维度已明确
- [x] 英雄状态机（ALIVE / REVIVING / WAITING）已明确
- [x] WAITING 非终态，可被救援
- [x] 救援窗口 10 秒，全员 WAITING 触发，窗口内救回即取消
- [x] 倒计时期间基地被毁不取消倒计时
- [x] 基地每个玩家独立，可在任意存活基地复活
- [x] 复活道具手动使用，状态机预留入口
- [x] 多玩家、多基地、游侠模式已明确
- [x] 联机友好架构原则已明确（暂不实现）
- [x] 数据归属原则已明确
- [x] 性能实现要求已明确（计数器 + Timer + 统一信号 + Host 权威 + 两套 Timer 分开）
- [x] 第十二步三批节奏已明确
- [x] 文档更新任务已明确并执行完毕
