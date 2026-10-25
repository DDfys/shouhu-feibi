# 代码架构约束 (ARCHITECTURE)

本项目为 Godot 4 (GDScript) 开发的肉鸽防守游戏。为了保证项目长期可维护，减少 AI 协作时的上下文爆炸，所有代码必须严格遵守以下架构规范。

> ⚠️ **单位框架的最高指示在 §十七**（单位 = 阵营 × 类型；效果与单位解耦；不存在 Boss 专属机制）——
> 动任何单位 / 效果 / 战斗机制之前，先读那一节。

## 一、目录结构（按功能分，不按文件类型分）

```text
res://
├── assets/                  # 纯美术和音频（不要放脚本）
├── data/                    # 纯数据，全部是 .tres 文件，禁止出现 .json
│   ├── cards/               # 卡牌数据 (CardData)
│   ├── series/              # 系列数据 (SeriesData)
│   ├── units/               # 单位数据 (HeroData 等) —— 落点规律见第四章
│   ├── enemies/             # 怪物数据 (EnemyData)
│   └── skills/              # 技能数据（预留）
├── docs/                    # 设计文档与架构文档
├── scenes/                  # 游戏场景
│   ├── ui/                  # UI 场景 (talent_panel / draw_panel / hero_stats_panel)
│   ├── units/               # **友方**单位场景
│   │   └── hero.tscn        # 英雄场景（CharacterBody2D + 地形碰撞体 + 索敌/Hitbox/Hurtbox）
│   └── enemies/             # **敌方**单位场景（与 scripts/enemies/、data/enemies/ 对称）
│       └── enemy.tscn       # 怪物场景（CharacterBody2D，只有本体碰撞体；Hurtbox/Hitbox 待第二刀）
├── scripts/                 # 脚本代码
	├── core/                # 核心全局单例 (EventBus, GameManager, NetworkBridge)
	├── effects/             # 效果容器这一层的东西（**不是机制**）：ConditionalEffect = 一组效果 + 一个触发条件
	│   ├── network_bridge.gd# 联机桥接占位（Autoload；单机时空操作）
	│   ├── player_data.gd   # class_name PlayerData：单个玩家的对局数据
	│   ├── wave_manager.gd  # class_name WaveManager：波次（准备倒计时 / 出怪 / 清空判定 / 结算 / 胜负）
	│   └── economy.gd       # class_name Economy：对局经济数值的唯一出处（开局金币 / 抽卡费 / 刷新费）
	├── stats/               # 公共属性模块 (StatBlock)，英雄/兵/塔/基地共用
	│   ├── stat_block.gd    # class_name StatBlock：三池计算器（**唯一**属性计算入口）
	│   └── effect_condition.gd # class_name EffectCondition：触发条件的纯函数（HP_BELOW / TIME_AFTER）
	├── cards/               # 卡牌系统逻辑 (CardData, CardEffect + 子类, CardPool, TalentSlot)
	├── heroes/              # 英雄实体与进度 (Hero, HeroProgress, HeroStateTracker)
	├── units/               # 单位通用模板 + 基地 / 出怪口
	│   ├── unit_data.gd     # class_name UnitData：英雄 / 兵 / 塔 / 基地的通用白板
	│   ├── hero_data.gd     # class_name HeroData，继承自 UnitData；力敏智、每级成长、经验曲线、主属性
│   ├── tower_data.gd    # class_name TowerData，继承自 UnitData；**建造费用 / 占地半径**（塔独有字段）
│   │                    # 【为什么塔建数据类、基地不建】判据 = 有没有独有数据字段：
│   │                    #   基地字段全在 UnitData 里（专属性是行为）→ 不建 BaseData；
│   │                    #   塔有 build_cost / build_radius → 建 TowerData。
	│   ├── base.gd          # class_name Base：基地实体（不移动 / 反击 / 血空即进入**游侠模式**，不判负）
	│   │                    # 【为什么不建 BaseData】基地的**专属性是行为不是数据** —— 它要的字段
	│   │                    #   （max_hp/attack/defense/攻速/射程）全在 UnitData 里，hp_regen_percent
	│   │                    #   也已加成 UnitData 的通用字段。等真出现基地**独有的数据字段**
	│   │                    #   （可建造槽位、武器化形态）再拆 BaseData，别提前建。
	│   ├── tower.gd         # class_name Tower：防御塔（不移动 / 接 StatBlock / 死了就没了）
│   ├── static_attacker.gd # class_name StaticAttacker：**不移动炮台的共用行为**
│   │                    #   （索敌 / 冷却 / 伤害 / 攻击线 + 闪白）—— 基地与塔共用，别抄第二份
│   ├── build_manager.gd # class_name BuildManager：放置状态 + 经济 + 合法性（RefCounted，仿 WaveManager）
│   ├── build_site.gd    # class_name BuildSite：建造工地（场景侧的手：放置预览 + 实例化塔，仿 SpawnGate）
│   └── spawn_gate.gd    # class_name SpawnGate：出怪口（位置由场景摆放，每波生成 N 只）
	├── enemies/             # 怪物实体与数据（行军 / 撞见谁打谁 / 攻击 / 死亡；波次在 core/wave_manager.gd）
	│   ├── enemy_data.gd    # class_name EnemyData，继承自 UnitData；层级、掉落、行为、Boss 骨架
	│   └── enemy.gd         # class_name Enemy，继承自 CharacterBody2D；数值抄自 EnemyData，**不接 StatBlock**
	├── map/                 # 关卡地形：固定路线 + 禁建区（第十刀）
	│   └── game_map.gd      # class_name GameMap：折线（**一处数据两个用途**）+ 禁建判据 + 相机边界 + 路带绘制
	│                        # 【纯数据 + 查询】不写游戏逻辑；折线数据摆在场景（main.tscn），将来到关卡场景
	├── controls/            # 操作层：选中 / 下令 / 相机（第二刀）
	│   ├── selection_controller.gd  # 单击点选 / 拖拽框选 / 右键下令（圆形预排布）+ 右键点敌方=指定攻击目标
	│   ├── selection_box.gd         # 拖拽中的选框（只负责画）
	│   ├── selection_ring.gd        # 单位脚下的选中圈（只负责画）
	│   └── camera_rig.gd            # 方向键 + 边缘滚动 + 中键拖拽 + 滚轮缩放 + 边界夹紧
	└── combat/              # 战斗层：伤害公式、攻击间隔、攻击可视化（第三刀）
		├── combat.gd        # class_name Combat：damage()=max(1,攻-防) / attack_interval()=1/min(攻速,上限)
		└── attack_line.gd   # class_name AttackLine：攻击线（只负责画；「目标闪一下」在 Combat.flash_hit）
└── tests/                   # 开发期自检脚本，不参与游戏运行（见 HANDOFF 第六节）
	├── selfcheck.gd         # 全链路自检（113 项）
	└── selfcheck_scene.tscn # 自检入口场景
```

## 二、Autoload (全局单例) 职责边界

只允许存在以下三个 Autoload，不得随意增加。

唯一例外：godot-ai 编辑器插件的调试 helper `_mcp_game_helper`（addons/godot_ai/runtime/game_helper.gd）——由插件启用时自动注册，只用于开发期把运行中的游戏接到 AI 工具，不属于游戏逻辑；游戏代码里禁止引用它。

**EventBus** (scripts/core/event_bus.gd)

职责：只定义信号 (signal)，绝对不写任何逻辑。

用途：所有跨系统通信必须经过 EventBus。

**GameManager** (scripts/core/game_manager.gd)

职责：持有当前对局的全局数据（`players: Dictionary`，peer_id -> PlayerData）。

用途：提供全局数据的读写接口。

限制：不允许在这里写卡槽逻辑（卡槽逻辑属于 TalentSlot），也不允许直接操作 UI。

**NetworkBridge** (scripts/core/network_bridge.gd)

职责：联机桥接，单机时为空操作（no-op）。

用途：游戏逻辑层只调用 NetworkBridge 的请求接口，不直接写网络代码；单机时请求函数直接执行本地逻辑，联机时通过 RPC 发给 Host。

限制：不持有对局数据（数据属于 GameManager），不写游戏规则。

## 三、通信规则（极其重要，违反必乱）

禁止系统间直接调用：

严禁在 draw_panel.gd 中直接调用 talent_panel.gd 的方法。

严禁使用 get_node("../../SomeOtherSystem") 来跨模块抓取节点。

必须通过 EventBus 通信：

系统 A 想要通知系统 B，做法是：发出 EventBus.xxx_signal.emit()，系统 B 自己去 connect()。

示例：抽卡后，TalentSlot 不修改 UI，只发 EventBus.talent_slot_updated.emit(cards)，UI 监听到后自己刷新。

UI 层禁止包含核心逻辑：

UI 只负责“展示”和“接收玩家输入”。

抽卡概率判定、占格计算、进化判定等，全部放在 RefCounted 脚本（如 CardPool、TalentSlot）中，UI 不碰。

## 四、数据规范

禁止使用 JSON 存储静态配置。

所有的卡牌、系列、技能、单位数据，必须使用 Godot 原生 .tres (Resource) 格式。

新建数据模板的流程：写一个 `class_name XxxData extends Resource` 的脚本 -> 在编辑器里右键新建资源 -> 选择该类型 -> 拖拽编辑。AI 不需要读取每个 .tres 的数据，只需要读取 .gd 模板即可理解数据结构。

### 单位数据的 .tres 放哪（落点规律）

**`data/<功能域>/` 与 `scripts/<功能域>/` 同名对应**：一个 `class_name` 的 .tres，
放在它**脚本所在功能域**的同名数据目录下。

| 脚本 | 数据目录 |
|---|---|
| `scripts/cards/card_data.gd`（CardData） | `data/cards/` |
| `scripts/cards/series_data.gd`（SeriesData） | `data/series/`（**特例**，见下） |
| `scripts/units/unit_data.gd`（UnitData） | `data/units/` |
| `scripts/units/hero_data.gd`（HeroData） | `data/units/` |
| `scripts/enemies/enemy_data.gd`（EnemyData） | `data/enemies/` |

- `data/` 下**只放 .tres**：不放脚本，也不放图片 / 音频（美术音频一律进 `assets/`）。
- 落点按**数据概念**分，不是严格镜像代码目录 —— `SeriesData` 就是特例：
  脚本在 `scripts/cards/`，但系列是独立数据域，所以数据进 `data/series/`。
- 怪物数据**不进** `data/units/`：`EnemyData` 虽然继承 `UnitData`，但怪物是独立功能域
  （有自己的层级 / 掉落 / Boss 流程），与「英雄 / 兵 / 塔 / 基地」分开存放。
- 新增数据域时，同时确认 `scripts/` 下有对应的功能域目录。

## 五、给 AI 的开发规则（必须严格遵守）

最小上下文原则：每次只允许修改指定的一个或两个文件。不要为了“理解全局”去读取不相关的模块代码，只读 ARCHITECTURE.md 和 HANDOFF.md。

最小改动原则：只实现当前需求，不要擅自重构或优化未提及的代码。

命名规范：脚本文件用蛇形命名（card_pool.gd），类名用 Pascal（CardPool），变量用蛇形（used_slots），信号用过去式（gold_changed）。

## 六、多玩家架构

- GameManager 持有 `players: Dictionary`（peer_id -> PlayerData）。
- 单机模式下，`players` 里只有一个本地玩家（peer_id = 0）。
- **基地是每个玩家独立的**：玩家 A 的英雄可以在任意存活基地复活（规则见 DESIGN「五、英雄状态机与失败条件」）。
- 与玩家相关的数据一律挂在该玩家的 PlayerData 上；需要「当前玩家」时取本地玩家的 PlayerData，不要另起一套全局变量。

PlayerData 字段：`peer_id`、`gold`、`pool`、`talent_slot`、`hero_progress`、`base_hp`、`base_max_hp`、`base_alive`、`is_spectating`、`playstyle`、`is_in_ranger_mode`。

- `playstyle`：该玩家走 RPG 流还是 RTS 流（架构预留）。
- `is_in_ranger_mode`：基地被摧毁后进入游侠模式（见 DESIGN「六、多玩家、多基地与游侠模式」）。
- `is_spectating`：观战状态（架构预留）。

## 七、联机友好架构（暂不实现，但架构预留）

### 1. 服务器权威原则

- 服务器（Host）权威，客户端只发指令、收状态。
- 所有状态修改走「指令 → Host → 广播」模式。
- 单机时请求函数直接执行本地逻辑。
- 联机时通过 RPC 发给 Host。
- 现在只写单机版本，但函数结构要预留网络层接口。

### 2. RNG 加种子

- `GameManager` 持有 `RandomNumberGenerator`，带种子。
- 抽卡、怪物生成等随机行为全部走这个 RNG，不要用全局 `randomize()`。
- 联机时 Host 广播种子，客户端用同一种子保证结果一致。

### 3. NetworkBridge 占位

- `scripts/core/network_bridge.gd`（Autoload），暂时空实现。
- 以后联机时，本地信号通过 NetworkBridge 转发到远端。

### 4. 联机方案选型（暂不决定，仅记录）

- Steam 联机：最省心，NAT 穿透和大厅全由 Steam 处理。
- Photon Fusion：有客户端预测，托管，按 CCU 计费。
- GD-Sync：零运维，全托管。
- Nakama：自建，完全掌控。
- WebSocket（内置）：网页版唯一选择。
- 以上方案对现有架构均兼容，游戏逻辑层无需重写。

## 八、数据归属原则

- 天赋格（TalentSlot）属于 `PlayerData`，**不属于 Hero**。
- 英雄只是天赋格效果的「消费者」。
- 英雄死亡不影响天赋格的读写。
- 金币、卡池也属于 `PlayerData`。
- 英雄实体、等级、经验、技能点、成长台账属于 `HeroProgress`。

## 九、HeroProgress（进度与身体分离）

- 英雄节点只是「身体」，进度是「灵魂」。身体可换，灵魂不灭。
- HeroProgress 字段：`hero_data`、`current_level`、`current_exp`（**整数**）、`skill_points`、`bonus_growths`、`owner_peer_id`、`can_revive_others`、`state`。
- 升级、加经验、发技能点，改的都是 HeroProgress，不是 Hero 节点。
- **经验曲线**：`exp_to_next() = ceil(xp_base × pow(current_level, xp_growth))`，**整数**（向上取整）。
  满级返回 **0**，约定为「**没有下一级**」的哨兵值 —— 拿它当分母（升级进度条）前必须先判 0。
  `xp_base` / `xp_growth` 仍是 float（曲线要用 `pow`），整数化只发生在出口。
- **经验入口只有 `Hero.add_exp()`**：`HeroProgress.add_exp()` 只改数值、**不触发重算**，
  属性不会跟着升级变。需要重算（成长卡生效）必须走 `Hero.add_exp()`。
- 替换英雄时，HeroProgress 保留，新英雄节点继承引用。

## 十、英雄状态机与性能要求

状态枚举：

```gdscript
enum HeroState { ALIVE, REVIVING, WAITING }
```

**落地位置（第八刀接线完成）**：

- 死亡入口：`Hero.take_damage()` 血量归零 → `Hero.die()` → `HeroStateTracker.on_hero_died(progress)`。
  **判定顺序（有存活基地 → REVIVING / 5 秒；否则复活技能道具 → 否则 WAITING）只在 tracker 里实现一次**，
  英雄只上报，不复制那份 if-else。
- `Hero` **不 queue_free**：状态挂在 `HeroProgress`（灵魂）上，身体留着**原地复活**（`_apply_state` 还原）。
  换身体 / 中途召唤仍然继承进度。
- 死亡中的英雄：`is_dead()` 为真（**怪靠它跳过尸体**，见第十五章）、不可见、不参与碰撞与受击，
  **退出 `selectable` / `unit` 组、保留 `heroes` 组**（见第十四章）。
- `hero_state_changed` 第一参**必须用 `HeroProgress.instance_id`**（不是 `owner_peer_id`）——
  同一个玩家的多个英雄要分辨得开（第八刀修的 bug）。

### 1. 状态管理用计数器

- 维护 `waiting_count` 计数器，**不要每次遍历所有英雄**。
- `set_state()` 是状态切换的**唯一入口**，自动维护计数器。
- 状态变化后立即检查是否全员 WAITING，决定是否启动救援窗口。
- 状态机规则本身（判定顺序、救援窗口、边界规则）见 DESIGN「五、英雄状态机与失败条件」。

```gdscript
var waiting_count := 0

func set_state(hero, s):
	if hero.state == WAITING:
		waiting_count -= 1
	hero.state = s
	if hero.state == WAITING:
		waiting_count += 1

	# 状态变化后立即检查
	if waiting_count == heroes.size():
		start_rescue_window()
	else:
		if rescue_timer and rescue_timer.time_left > 0:
			rescue_timer.stop()

func check_game_over():
	if waiting_count == heroes.size():
		start_rescue_window()
```

注：上面是需求给出的参考实现，`heroes` 是「本局所有玩家英雄」的集合，真正的宿主由对局管理器持有；救援窗口时长与判定见 DESIGN「五、英雄状态机与失败条件」。

### 2. 救援窗口用 Godot Timer 节点

- 不要用 `_process` 每帧累加。
- 用 `Timer.new()` + `one_shot = true` + `timeout` 信号。

```gdscript
func start_rescue_window() -> void:
	if rescue_timer == null:
		rescue_timer = Timer.new()
		rescue_timer.one_shot = true
		rescue_timer.wait_time = 10.0
		rescue_timer.timeout.connect(_on_rescue_window_timeout)
		add_child(rescue_timer)
	rescue_timer.start()

func _on_rescue_window_timeout() -> void:
	if waiting_count == heroes.size():
		EventBus.game_over.emit()
```

### 3. 重新检查 WAITING 英雄用统一信号

- 用 `EventBus.revive_ability_gained` 统一信号。
- 只 connect 一次，不要累积连接。

### 4. 联机时 Host 权威

- `waiting_count` 和 `rescue_timer` 由 Host 维护。
- 客户端只接收 `hero_state_changed` 同步。

### 5. 两套 Timer 分开

- 英雄复活倒计时（5 秒）：每个英雄一个。
- 救援窗口倒计时（10 秒）：全队一个。
- 不要混用。

### 6. 性能预算

- 最坏情况 6 人联机，全部操作都是 O(1) 或 O(n≤6)。
- CPU 占用可忽略。

## 十一、碰撞层编号（2D 物理层）

| 层 | 名字      | 用途     |
| - | ------- | ------ |
| 1 | 地形      | 墙/障碍   |
| 2 | 英雄      | 英雄本体   |
| 3 | 友方单位    | 兵、塔、基地 |

**兵与塔同层（第十一刀）**：`soldier.tscn` = `collision_layer = 4`（层3）+ `collision_mask = 1`（地形），
与 `tower.tscn` 逐字一致。**这是「兵能挡路」成立的前提**：怪的 `collision_mask = 5` 含层 3，
所以怪会撞到兵；改成英雄那套（层 2）怪的 mask 根本不含它，**兵挡不住任何东西**。
代价是**兵之间不互推**（兵海那一刀用 Crowd 位置松弛解决），兵也不撞英雄/塔（mask 只有地形）。

**怪会被建筑挡住（第九刀）**：`enemy.tscn` 的 `collision_mask` = **5**（层 1 地形 | 层 3 友方单位），
所以塔是**真的障碍物**（RTS 流「塔墙堵路」的策略前提）。英雄的 mask 仍是 1（英雄可以穿过塔，待地形那一刀一起定）。
⚠️ 怪没有寻路，被挡时只靠 `move_and_slide` 沿圆形碰撞体滑走 —— 塔墙的堵死风险见 HANDOFF 第五节缺口。
| 4 | 敌方单位    | 怪物     |
| 5 | Hitbox  | 攻击判定   |
| 6 | Hurtbox | 受击判定   |
| 7 | 索敌      | 感知半径   |

在 项目设置 → 层名称 → 2D 物理 里配置名字，代码里不要写魔法数字。

## 十二、EventBus 信号列表

经济：

- `gold_changed(new_amount: int)` —— 余额变了，参数是**新余额**
- `gold_spent(amount: int)` —— 花了多少，参数是**本次扣款额**（两个都发，语义分开）
- 发送方只有 `GameManager.add_gold()` / `spend_gold()`：**先扣钱，再发 `gold_changed` + `gold_spent`**。
  接收方目前是 `draw_panel`（刷金币 Label 与按钮可用状态）。

抽卡：

- `card_drawn(card_data: Resource)`
- `talent_slot_updated(cards: Array)`

波次：

- `wave_started(wave_index: int)` —— 一波开始，出怪口已生成怪
- `wave_cleared(wave_index: int)`（第七刀补 wave_index）—— 本波怪**全死**（只数本波生成的，不含上一波残留）
- `wave_prep_tick(seconds_left: float)` —— 准备阶段每秒一次，HUD 倒计时用
- `base_hp_changed(peer_id: int, current: float, max_hp: float)` —— 基地血量（只在整数位变化时发，不刷屏）

战斗：

- `enemy_died(gold_drop: int, exp_drop: int, position: Vector2)`（**第七刀改签名**）——
  **一个死亡信号带全信息**：金币、经验、位置。将来的击杀计数、掉落物也往这里加，不要再开第二个死亡信号。
  发送方 `Enemy.die()`；接收方 `GameManager._on_enemy_died`：加金币 + **按半径分发经验**。
  经验规则：以死亡位置为圆心、`GameManager.EXP_SHARE_RADIUS`（1200）内的**所有英雄各得全额**（不平分）；
  半径内没有英雄 → 丢弃；基地不是英雄，不参与。**没有击杀归属（last_hit 已在第七刀删除）。**
  **单机全部加给本地玩家**；将来要多玩家归属，得先让怪物记录击杀者 peer_id，那时再加参数。

生产（第十一刀）：

- `soldier_queued(soldier_data: Resource)` / `soldier_spawned(soldier: Node2D)` —— 兵入队 / 兵出厂。
  发送方 `Base.try_enqueue_soldier()` / `Base._spawn_soldier()`；接收方 `build_panel`（刷队列显示）、自检。
  **不新增「生产完成」之类的第二个信号** —— 兵的到场就是 `soldier_spawned`，面板自己读一次队列。

Boss（第十一刀）：

- `boss_spawned(boss: Node2D)` / `boss_hp_changed(boss, current, max_hp)` / `boss_died(boss)` ——
  发送方 `Enemy`（`enemy_data.tier == BOSS` 时才发）；接收方 HUD 的 Boss 血条。
  **带节点引用**是为了多 Boss 不串血；`boss_hp_changed` 只在整数位变化时发（与 `base_hp_changed` 同款防刷屏）。
  ⚠️ HUD **不轮询 `bosses` 组** —— `queue_free` 之后轮询会解引用已释放节点。

选择与操作：

- `build_mode_changed(build_id: String)`（第九刀新增）—— 放置模式开关：`build_id` 非空 = 进入某种塔的
  放置模式，`""` = 退出（右键 / Esc / 再次点按钮 / 建成后取消）。消费者：`build_panel`、自检。
  **世界输入不走这个信号**：输入由 `SelectionController` 收口后直接转调 `BuildManager` 的 API（同步查询）。
- `tower_built(tower_data: Resource, position: Vector2)`（第九刀新增）—— 建造成功、塔已生成。
  发送方 `BuildManager.confirm_place()`；将来的提示 / 音效 / 统计订阅它，不要在 UI 里轮询场景树。
- `selection_changed(units: Array)` —— 选中集合变化。发送方 `SelectionController._set_selection()`；
  接收方 `hero_stats_panel`（属性面板）。
  **UI 不要去 get_node 抓 SelectionController**，一律订阅这个信号（ARCHITECTURE 第三章）。
  面板同时还订阅 `talent_slot_updated`：抽卡 / 移除卡之后重读一次选中单位的属性，**不额外新增信号**。

英雄与基地：

- `hero_died()` —— 发送方 `Hero.die()`（第八刀开始真的会发）；
  **在状态机落定之后广播**，订阅者收到时 `is_dead()` 已经是 true。目前无消费者（留给 UI / 音效）。
- `base_destroyed()`（单机时代的信号；**已不再发送**，多玩家下由 `player_base_destroyed(peer_id)` 取代）
- `hero_leveled_up(hero_progress)`（新增）
- `hero_exp_changed(hero_progress)`（第六刀新增）—— 经验值变化，**不一定升级**；面板靠它刷经验条。
- `player_base_destroyed(peer_id)`（新增）—— 发送方 `GameManager.on_player_base_destroyed()`。
  **基地被毁 ≠ 失败**：只是该玩家进入游侠模式（`is_in_ranger_mode = true`）。
- `game_over()` —— **唯一发送方 `HeroStateTracker._on_rescue_window_timeout()`**（第八刀收口）：
  全员 WAITING 撑过 10 秒最后救援窗口才判负。`Base.die()` 里那句临时 emit 已删除。
- `game_victory()`（新增）—— 第 30 波清空（`WaveManager._on_wave_cleared`）。
- `hero_state_changed(hero_id, new_state)`（新增）—— **`hero_id` 是 `HeroProgress.instance_id`**
  （每个灵魂唯一、换身体不变），**不是 `owner_peer_id`**：同一玩家的多个英雄必须分辨得开
  （main.tscn 的 HeroA / HeroB 都属玩家 0）。接收方 `hero.gd._on_hero_state_changed`。
- `hero_revived_by_ally(target_peer_id, reviver_peer_id)`（新增，暂无发送方）
- `revive_ability_gained()`（新增，暂无发送方；`HeroStateTracker` 已订阅 ——
  它是「WAITING 不是终态」的重新检查入口）

## 十三、属性层与伤害结算层（架构备注）

「属性层」和「伤害结算层」是**分开的两层**，不要混淆：

**属性层（StatBlock）** —— 处理力敏智 / 攻防 / 血 / 攻速 / 移速 / 射程等属性加成。

**三条消费者路径（第九刀立两条，第十二刀加第三条）**：

| 消费者 | 白板来源 | 额外输入 | 代码 |
|---|---|---|---|
| 英雄 | `HeroData` | **等级成长 + 成长台账**（都在 `HeroProgress` 上）+ 容器 + 条件 | `Hero.recalculate_stats()` |
| 塔 / 兵 | `UnitData`（`TowerData` / `SoldierData`） | 容器（本刀无写入方） | **`UnitStats.recalculate()`** |
| **怪物** | `EnemyData` | 出厂被动 + 词缀 + 容器 + 条件 | **`Enemy.recalculate_stats()`** |

### 怪物接入属性层：**两次规则反转的完整记录**（动手前先读这段）

- **第一~十一刀**：`enemy_data.gd` 文件头与本章都明文写着「**怪物永远不构造 `unit_context`、
  永远不走 `StatBlock.apply()`、永远不写 `HeroProgress` 台账**」，理由只有一条：
  **卡只作用于友方单位** —— 怕给卡开一个「作用于敌方」的口子。
  当时怪物的数值是「生成时从 `EnemyData` 抄一次、之后不再重算」。
- **第一次反转（第十二刀·旧方案，已作废）**：让怪物走 `StatBlock`，但用一个哨兵
  `StatBlock.NO_UNIT_TYPE = -1` 把 `unit_type` 挡住，逼词缀必须写 `target_type = ALL_UNITS`。
  → **作废原因**：那等于给「怪物」单开一条特殊路径，违反 §十七「单位 = 阵营 × 类型、
  不存在专属机制」。**哨兵已删除**，自检 X2 一并移除。
- **现行方案（第十二刀·替换式重构）**：怪物 is-a `UnitData` 的第三个消费者，
  **`unit_type` 填它的真实类型**（小兵型怪 = `SOLDIER`，Boss 同样是 `SOLDIER`），
  `faction = ENEMY` 由 `UnitData.faction` 表达。
  「不能作用于敌方」**由数据来源保证**（怪物没有天赋格、卡只进玩家的天赋格），
  不靠一个哨兵值把它过滤掉 —— 机制层不为怪物留特例。
- **为什么必须接属性层**：阶段 / 残血狂暴 / 限时强化 / 词缀的本质都是
  「**怪物自己白板的数值修正**」。不接的话只能给怪物另写一套「倍数 / 加法」系统，
  于是三池顺序、`PERCENT` 点数、桶 key 规则**全部要再实现一遍**，两套算法迟早漂移。
- **仍然禁止（红线，只剩一条）**：**不往 `CardEffect.TargetType` 加 `ENEMY`**
  —— 「卡作用于敌方」的口子不开；阵营归 `UnitData.faction`，类型归 `UnitType`，两者正交。
  另一条从来没变：怪物**不写 `HeroProgress` 台账、不吃玩家的天赋格**。
- **条件效果的两条硬规矩**（第十二刀，都踩过坑）：
  1. **`hp_ratio()` 在 `max_hp <= 0` 时返回 `1.0`，不是 `0.0`**。单位刚生成、血量上下限还没算出来时，
	 「血比 = 0」会被读成**濒死** → 卡的 `HP_BELOW` 条件在出生瞬间成立，写进一条**幻影加成**
	 （实测：满血英雄攻击 60 → 90，直到下一次重算才清掉；自检 T3/V3 因此偶发假失败）。
  2. **单位自身的条件用「边沿」判、卡带来的条件用「状态」判**：前者只在 `take_damage()` / 每秒 tick 那一刻
	 跨阈值才写容器（一次性永久），后者每次重算重新评估（条件不成立就整条消失）。两者**不能混用同一套判定**。
- **血上限变化的语义**（第十二刀定案，别混）：
  - **抽卡 / 条件加血**（英雄 / 塔 / 兵 / 怪）：**只夹不回** —— `current_hp = min(current_hp, max_hp)`，
	效果不该治疗你；回血也不撤销条件（单位自身条件一次性永久）。
  - **卡的条件效果**是**持续判定**：条件不成立时条目整条消失，血上限随之回落（旧的 `preserve_hp_ratio`
	「按比例保血」公式随旧方案一起删除了 —— 现行实现里没有任何地方会替玩家补血）。

- 两者共用 `StatBlock.apply_all()`（逐条 apply → 三个池）与 `StatBlock.match/_matches` 过滤，不各写一遍循环。
- **兵 / 塔没有力敏智**：`UnitStats.base_stats()` 里**不写 STR/AGI/INT**，所以 `convert_attributes` 的换算项恒为 0。
  `primary_attr` 传 **`StatBlock.NO_PRIMARY_ATTR`（-1）**——这是一个**有名字的「没有」**，不是随便填个非法值：
  第六刀的坑正是「非法主属性被静默跳过而没人发现」（`HeroData.primary_attr` 写成 0=MAX_HP，
  「主属性每点 +1 攻」整段失效）；`expand_stat()` 对 `PRIMARY_ATTR` 先卡 `unit_type == HERO`，所以塔传什么都不会生效。
- **`ALL_STATS` / `PRIMARY_ATTR` 是伪属性**：只在输入侧出现，`expand_stat()` 是唯一展开点，绝不写入存储结构。
- 唯一计算入口是 `apply(effect, unit_context)`；过滤在私有的 `_matches`，台账等「不产生属性加成」的只读路径用公开谓词 `targets()`（计算入口仍然只有 `apply`）。
- `unit_context` 是**纯数据快照**（不是节点引用），含 `base_stats` / `primary_attr` / `unit_type` / `unit_id` / `owner_peer_id` / `source_peer_id`。
- **三个池**，`apply()` 返回 `{base_flat, percent, bonus_flat}`：
  - `base_flat` —— **白字固定值**：力敏智换算**之前**加，**会被百分比放大**（`StatModifierEffect.pool = BASE`，**默认**）
  - `percent` —— 百分比桶，按 **(stat_type, source_uid)** 分桶：同一 uid 相加，不同 uid 相乘
  - `bonus_flat` —— **绿字固定值**：百分比**之后**加，**不吃百分比**（`pool = BONUS`）
- **计算顺序固定**（`StatBlock.recalculate(base_stats, primary_attr)`）：
  **a** 基础值 → **b** +白字固定值 → **c** 力敏智各自 ×百分比桶（+绿字固定值）→
  **d** 用【**最终力敏智**】做换算，产物加到派生属性的白字上 → **e** 派生属性 ×百分比桶 →
  **f** +绿字固定值 → **g** = 最终值（攻速夹上限）。
- **换算必须吃「最终力敏智」**（第六刀修正）：力量 264 就该给 264 攻击。
  换算搬进 `recalculate` 而不是留在调用方，就是因为**它要读 c) 算完的力敏智**。
  旧顺序把换算放在百分比之前，让「+999% 全属性」只改面板数字、对攻/血/防/攻速**零影响** —— 等于废卡。
- `get_base()` 读到的攻/血**已含换算产物**（war3 语义：主属性带来的攻击算白字）；
  `get_bonus()` 拿到的是「力敏智百分比带来的那部分 + 派生属性百分比的放大 + BONUS 池固定值」。
  面板按 war3 惯例两者都显示，形如 `力 264 (+240)`。
- `ALL_STATS`（严格 = 力 + 敏 + 智）与 `PRIMARY_ATTR`（运行时取 `unit_context.primary_attr`）是**伪属性**：只允许出现在 CardEffect 的输入里，只在计算器入口展开 / 解析，**绝不写入任何存储结构**。兵 / 塔没有力敏智，命中伪属性时静默失效。
- CardEffect 里 `PERCENT` 的 `value` 填**百分数点数**（999 = +999%）；除以 100 只发生在计算器出口（`StatBlock.points_to_ratio()` 是唯一出口），`.tres` 与台账一律保存原始点数。
- **台账（`HeroProgress.bonus_growths`）也是存储**：写入前必须把伪属性展开成真实属性（统一走 `StatBlock.expand_stat()`），存储里**只能有真实属性**。
- **两个 uid 语义不同，不要混用**：
  - 桶 key `source_uid`（`StatBlock.add_percent`）= **效果来源**标识，取 `card.id` → 同名卡**相加**、不同卡**相乘**。
  - 台账组 key `instance_uid` = **一次登记的卡实例**标识，形如 `hp3_g_pct#1`（英雄作用域前缀 + 卡 id + 序号），卡实例级唯一。
	一次登记 = 一个 `instance_uid` = **一组**记录；增删按「登记组」计数、**整组**删除，**不按记录条数** —— 这样一张卡带多条成长效果、或伪属性展开成多条记录，都不会重复登记或多删。
- **`growth_retroactive`（补齐开关，`GrowthEffect` 上的 bool）**：
  `true` = 补齐，从 **1 级**算起；`false` = 不补齐，从「**英雄第一次看到这张卡时的等级**」算起。
  它只在两处参与：① 落账时决定 `retroactive_level`；② 取用时算 `span = current_level − retroactive_level`，**`span <= 0` 时该项为 0**（所以获得当级不涨）。
  推论：抽卡早于英雄存在时，英雄首次看到卡就是 1 级 → **视同补齐**。
- `ValueType`（FLAT / PERCENT）在 `CardEffect` 基类**只定义一次**，`StatModifierEffect` 与 `GrowthEffect` 共用。
  **成长效果同样支持两种模式**：固定值成长进基础属性；百分比成长进 `(stat_type, source_uid)` 桶（uid = 来源卡 id）。
  两条路都遵守「点数输入、出口除 100、台账存原始点数」。

**伤害结算层（战斗层）** —— 第三刀已落地最基础的一条：
伤害公式 `Combat.damage(攻击, 防御) = max(1, 攻击 - 防御)`，攻击间隔 `Combat.attack_interval(攻速) = 1 / min(攻速, StatBlock.ATTACK_SPEED_CAP)`，
两者都在 `scripts/combat/combat.gd`，英雄与怪物共用同一处实现（**不接 StatBlock 的 apply / 台账 / unit_context**）。
「对 Boss 伤害 +10%」「受到 Boss 伤害 -10%」「暴击」「穿甲」这类**条件性修正**仍未做 ——
它不改变属性值，只改变伤害结算那一步的结果。

两层**正交**：一张「对 Boss 伤害 +10%」的卡，不需要新的 `StatType`，它需要的是「条件修正器」机制
（condition 或独立的 `DamageModifier`）。

**禁止把「对 Boss 伤害」这类条件修正塞进 `StatType`。**

**对局规则常量放哪**：按领域分文件，**不要堆在 `GameManager` 上**。
- 已抽出的：`scripts/core/economy.gd`（开局金币 / 抽卡费 / 刷新费）。
- **暂放** `GameManager` 的：`EXP_SHARE_RADIUS`（击杀经验的分享半径）—— 代码里标了 `【临时放这】`。
  等这类战斗规则常量多了（伤害减免、索敌半径、复活时长…）一并抽成独立文件，参照 `Economy`。

## 十四、选中与分组（selectable / unit / building / heroes）

**「层」和「组」是两回事**：第十一章的碰撞层管物理碰撞；本章的组管**可选择性**与**索敌**。
不要用碰撞层做选取（本项目也没有供选取用的 Hurtbox / Hitbox）。

| 组 | 成员 | 用途 |
|---|---|---|
| `selectable` | 英雄、兵、塔、基地（**全部**可选对象） | **点选**的命中集合 |
| `unit` | 英雄、兵 | 框选**优先级第一档** |
| `building` | 塔、基地 | 框选**优先级第二档** |
| `heroes` | 英雄 | **怪物索敌第一档**（取最近的一个）+ **击杀经验的名单** |
| `soldiers` | 兵（第十一刀） | **怪物索敌第二档** —— 英雄 > 兵 > 建筑 |
| `bosses` | Boss 怪（第十一刀） | 调试/统计用；**HUD 血条不靠它**（靠 `boss_*` 信号） |
| `enemies` | 怪物 | **英雄/兵自动索敌**（取 `attack_range` 内最近的一个） |

**为什么兵另起 `soldiers` 组，而不是塞进 `heroes`**：`heroes` 是**击杀经验的名单**
（`GameManager.distribute_exp` 按它发经验，兵没有 `add_exp` 不该进），把它当"所有战斗单位"用会让两个概念互相绑死。
第十一刀加档之后，**`heroes` 组的语义一个字没动** —— H7（把英雄全移出 heroes → 怪改打建筑）、
S6（怪不追尸体）、R3 这些老断言逐条原样通过。

- **死亡中的英雄退出 `selectable` + `unit`，保留 `heroes`**（第八刀）：
  尸体不能被点选、不能下令；击杀经验按「半径内**所有英雄**各得全额」发（DESIGN §七），所以名单要留着。
  **「怪不追尸体」靠 `Hero.is_dead()`，不靠退组** —— 两件事解耦，别把其中一个当另一个的开关。
- 一个英雄同时进 `selectable` + `unit` + `heroes`；一个塔进 `selectable` + `building`；
  一只怪只进 `enemies`（**不进 `selectable`**：怪物不可被框选、不可被点选，只能被右键指定为攻击目标）。
- **入组写在代码里**（`hero.gd._ready()` 里的 `add_to_group`），**不写在 `.tscn`** ——
  这样场景预置的、运行时生成的、测试里造的实例都会自动进组，不会漏。
- **不硬编码「英雄」**：将来兵只要进 `unit` 组，自动就能被框选。

**点选**：查 `selectable`，鼠标世界坐标到单位中心距离 ≤ 该单位的 `pick_radius`（英雄 = 24）。
**框选**：先遍历 `unit`，非空即返回；`unit` 为空才遍历 `building`；两边都空 = 取消选择。
命中判定用 `rect.grow(pick_radius).has_point(中心)`。
**节点没有 `pick_radius` 时按默认 24 处理** —— 这个默认值是**留给测试的**
（自检拿一个裸 `Node2D` 当「假建筑」来验框选优先级）。

**怪物索敌**：`enemy.gd` 遍历 `heroes` / `building` 组比距离取最近，**不用 Area2D**。
⚠️ 第七刀起它不是「没英雄就停下」，而是**行军模型** —— 见第十五章；只有「既没撞见敌人、又没有行军目的地」才 `velocity = ZERO`。
**英雄自动索敌**：`hero.gd` 遍历 `enemies` 组，只在 `attack_range` 内取最近的（**原地打，不追出范围**）；
右键指定的目标优先于自动索敌，且会接管移动（走过去打）。

**输入分层**：世界的选择 / 下令走 `_unhandled_input`（Godot 会自动滤掉已被 UI 消费的事件）；
相机平移与缩放走 `_process`（需要连续响应）。运行时注册的 InputMap action 一律先 `has_action` 判重，
不写 `project.godot` 的 `[input]` 段。

玩家视角的操作描述见 DESIGN「三、流派与操作层」§4 操作框架。

## 十五、敌人 AI（行军模型）与 UI 层号

### 1. 敌人 AI = **行军模型**，不是仇恨模型

**权威定义在 DESIGN §四.2**，这里只写**代码落点**，避免两处走样：

| 概念 | 代码 | 说明 |
|---|---|---|
| 行军目的地 | `Enemy.destination` | 出生时绑定「该打哪个基地」。`SpawnGate` 显式绑定；`Enemy._ready` 兜底认领场景里第一个建筑 |
| 途经点 | `Enemy.march_path` / `SpawnGate.waypoints` | 先走完途经点再打目的地。**本刀留空 = 直线路线**；地形进来直接塞点，**移动逻辑不用改** |
| 撞见距离 | `EnemyData.aggro_radius`（400） | 进入这个范围才锁定；**英雄优先于建筑**（不是按距离混合排序） |
| 脱战距离 | `EnemyData.leash_radius`（600） | 锁定目标跑出这个范围就放掉，回去继续行军 |
| 到达判定 | `stop_distance` vs `arrive_radius × 2` | **要打的目标**停在停距上；**只是路过的途经点**走到就算到（两者混用会让途经点永远到不了） |

**三条不能违反的**：
1. **基地是路线终点，不受任何仇恨半径限制。** 把基地当「仇恨候选」是设计错误 ——
   曾经用 1200 的大罩子同时罩英雄和基地，结果怪丢下路线去追人。
2. **锁定必须校验**（`_valid_locked()`）：目标要①还在 ②**仍属敌方组** ③没死 ④在 leash 内。
   只判「还在 leash 内」的话，一个被移出组的单位会被永远追着打。
3. **英雄永远优先**：锁定建筑期间若有英雄进 `aggro_radius`，英雄立刻接管。

### 2. CanvasLayer 层号（**同层会按节点顺序乱叠，不要再加 `layer = 1 的新层**）

| layer | 内容 |
|---|---|
| **1** | `UILayer` / 抽卡面板（DrawPanel） |
| **5** | 属性面板（HeroStatsPanel） |
| **6** | 建造与生产面板（BuildPanel，右下角；只在选中基地且 `can_build()` 时显示）—— 上半区塔（放置型）+ 下半区兵（生产型，第十一刀） |
| **10** | HUD（波次 / 基地血量 / 金币 / 准备倒计时 / 准备按钮 / 胜负提示） |
| **20** | 天赋弹窗（TalentPanel，模态，要压住 HUD） |
| **30** | 胜负遮罩（ResultLabel） |

输入方面：**全屏 Control 的 `mouse_filter` 绝不能是 STOP**，否则世界里任何点击都会被 GUI 吃掉、
永远到不了 `_unhandled_input`（选中会整片失效）。UI 面板根节点用 `IGNORE`，按钮自身保持 STOP。

## 十六、地形：固定路线 + 禁建区（第十刀）

**一句话**：折线**一处数据两个用途** —— 它既是怪的途经点，也是禁建区的中心线。

| 角色 | 数据/接口 | 说明 |
|---|---|---|
| 数据源 | `GameMap.paths: Array[PackedVector2Array]` | 多条折线（单机只用第 0 条；多人时每个出怪口一条）。**摆在场景里**，不是 .tres |
| 路径 | `SpawnGate.path_index` → `GameMap.path_points(i)` | 三级兜底：GameMap → 手填 `waypoints` → 空（直线） |
| 禁建 | `GameMap.is_buildable(pos, build_radius)` | `点到折线距离 ≥ road_half + road_build_gap + build_radius` |
| 相机 | `GameMap.bounds()` | `CameraRig` 有地图就覆盖自己的 `@export bounds`，没有就用兜底值 |
| 绘制 | `GameMap._draw()` | 禁建带 + 路带 + 中心线 + 拐点。**只负责画**，换美术时删掉即可，查询接口不变 |

**为什么不做寻路**（DESIGN §四.2）：怪走固定路线、路面是禁区 → **塔墙堵死从规则上不可能构造出来**。
这与老项目（`aaa01/IronEmpire` 的 `GameMap.PATH_POINTS` + `is_buildable`）同构；
参考实现：逐段投影求「点到折线距离」的公式照抄老项目 `GameMap.dist_to_road()`。

**两条铁律**：
1. **找不到 GameMap 一律回退，不报错**（不是所有场景都有地图：自检里大量独立世界、将来的小关卡）。
2. **改折线必须同时想两件事**（路径 + 禁建）—— 这就是「一处数据」的意义；拆成两份必然漂移。

## 十七、单位框架总纲（**最高指示** —— 任何新单位 / 新效果 / 新机制先读这一节）

> 原文（用户，第十二刀）：
> 「单位框架一定遵循**模块化，通用化，兼容单位编辑器**。一个任意单位由**容器写入单位标签、单位类型、
> 给予不同效果与技能**而生成，即，**一个小兵在加上「敌对」「boss」等标签后，它就是一个拥有小兵数值和技能的敌方 Boss**。」

**怎么落实**（下表就是「指示里的词 → 代码里的落点」，**不要另造一套**）：

| 指示里的词 | 代码里的落点 | 说明 |
|---|---|---|
| **单位标签** | `UnitData.faction`（FRIENDLY / ENEMY）+ `EnemyData.tier`（NORMAL / ELITE / BOSS） | 「敌对」「Boss」就是这两维上的**值**，不是一个新系统 |
| **单位类型** | `UnitData.unit_type`（HERO / SOLDIER / TOWER / BASE） | **阵营与类型正交** —— `UnitType` 里永远不会有 `ENEMY` |
| **效果** | `passive_effects`（静态：白板 + 天赋格）+ `active_effects`（运行时容器，key = 来源 uid）+ `conditional_effects`（条件效果，触发后写进 active_effects） | **来源各异、应用统一**：展平后走 `StatBlock.apply_all` |
| **技能** | `UnitData.skills`（主动，Q/W/R）+ `UnitData.auras`（被动光环，E 槽） | 技能同样是「往容器里写一组效果」：**限时写入**，`duration` 秒后自动删 —— 不新开机制 |
| **限时光环** | `SustainedAuraEffect` + `SustainedAuraInstance`（**复用 `AuraEmitter`** + 倒计时）；行为类友方领域走 `SustainedAoeEffect.friend_only` | 与常驻光环「同一种效果、两种触发」；属性类载荷走光环、行为类载荷走 AOE，两条路不混 |
| **变身** | `TransformEffect`（行为类效果）→ `Hero.transform_to()`；形态由 **`Hero._form_data`** 承载 | 灵魂（`HeroProgress.hero_data`）与身体（`_form_data`）分离：临时变身只改身体，永久变身换灵魂白板 |
| **持续行为实例** | `PeriodicActionInstance`（Node2D）+ 三种子类；由 `ProjectileEffect` / `SustainedAoeEffect` / `SustainedDirectionEffect` 生成 | 「看得见 + 每周期判定 + 有生命周期」的节点；**每周期仍走 `ActionRunner`**，执行入口不新增 |
| **目标类型** | `SkillData.target_mode`（SELF / UNIT / POINT / DIRECTION）→ `SelectionController` 的第三段待命态 | 属性类不需要点地面，**行为类按目标类型**；待命态与放置模式同构（全吞事件） |
| **行为类效果** | `ActionEffect`（**不继承 `CardEffect`**）→ 由 `ActionRunner.run_all` 执行；入口挂在 `SkillData.actions` | **一次性触发**（伤害 / 召唤 / 投射物 / 变身），**不进 `active_effects`、不走属性层、不需要 target_* 字段** |
| **写入方（谁往容器里写）** | ① 条件效果 `ConditionalEffect`（第十二刀）② **光环 `AuraEmitter`（批 1）** ③ **技能 `SkillBook`（批 2）** | 三者共用 `EffectWriter.write/remove` 与同一个容器，**容器与重算路径不为它们改一行** |
| **容器** | `.tres` 白板（设计时）+ 节点上的 `active_effects`（运行时） | **单位编辑器写的就是 .tres 上那几个字段** —— 编辑器的可编辑面 = 白板字段面 |

**由此推出的三条硬规矩**：

1. **不存在「Boss 专属」的代码或资源类。** Boss 只是一份填了 `faction = ENEMY` + `tier = BOSS` +
   若干 `conditional_effects` 的 `EnemyData`。任何单位填同样的字段就获得同样的能力 ——
   「小兵 + 敌对 + boss 标签 = 拥有小兵数值与技能的敌方 Boss」这句话在数据层是**逐字成立**的。
2. **新效果来源 = 新的写入方，不是新的机制。** 光环 / Debuff / 技能都往 `active_effects`
   这个容器里写（key = 来源 uid），**不改容器、不改重算路径、不加新的资源类**。
   写入方一律走 `EffectWriter`（唯一写入口，带「写完立刻重算」），不要自己去动那个字典。
   - **条件效果**：条件跨阈值 → 写一次，**永久**（容器里有 key = 已触发）；
   - **光环**（`AuraEmitter`，挂持有者身上）：每 0.25 秒把效果写进「范围内符合 `faction_filter` 的单位」，
	 离开范围删 key；**持有者死亡 / 离场 → 主动清掉所有目标的 key**（不主动清 = 目标永久吃加成）；
   - **技能**（`SkillBook`，每英雄一本）：按键触发 → 按 `target_filter` 筛范围内目标 → 写一次，`duration` 秒后删；

   ⚠️ **属性类与行为类是两条平行的路**（第十四刀定案）：容器里**只能装 `CardEffect`**；
   行为类（`ActionEffect` 子类：伤害 / 召唤 / 将来的投射物与变身）**一次性触发**，由 `ActionRunner` 执行，
   **不进容器**。两条硬约束：① `StatBlock` 不为行为类改一行（它对非 `CardEffect` 天然过滤）；
   ② 行为类的执行入口**唯一**（`ActionRunner.run_all`）—— 加新行为效果 = 新子类实现 `execute()`。
	 升级只缩放数值与冷却（`scaled_effects(level)` 生成**副本**，不动 .tres 里那份共享对象）。
3. **效果与单位解耦**：`CardEffect` 只描述「改什么」，不认识「谁带的」；过滤在 `StatBlock._matches`，
   计算在 `StatBlock`，分发在各单位自己的 `_collect_effect_sources()`。

**反例（明确禁止）**：为 Boss 单独写 `BossPhase` / `BossData` / `boss_*.gd` 之类的专属类；
把「阶段」「狂暴」「词缀」「光环」做成各自独立的机制与各一套容器 —— 它们全都是**条件 / 无条件的 `CardEffect`**，
只是触发方式与写入方不同。

---

## 十八、天赋包系统（第十六刀 · 批 34）

> 目标：玩家写**自然中文表格** → 导入器翻成 `CardData` / `CardEffect` / `UnlockRule` → 与内置卡同一条管线。
> 规范与写法见 `docs/天赋包模板.md`（v3）；本节只讲**架构决策与边界**。

### 18.1 分层

```
表格(.csv/.xlsx)
  └─ [编辑器] addons/unit_editor/unit_editor_core.gd  ← 纯解析 ✓ 可无头测 ✓ 不写文件 ✗
	   ├─ parse_effect_token()        属性 / 层数 / 合并写法
	   ├─ parse_conditional_token()   触发类（击杀 / 波次 / 残血 / 等级 / 每回合）
	   ├─ parse_grant_token()         获得卡 / 复制 / 加池
	   ├─ parse_counter_token()       计数器（荣光 / 旧部 / 武道造诣 / 刷新次数）
	   ├─ _parse_settle_token()       结算类（= 波次结算时）
	   ├─ _parse_damage_taken_token() 受伤触发的临时 buff
	   ├─ parse_unlock_condition()    解锁条件 → UnlockRule
	   └─ _is_prose()                 说明文字判定（第三堆 ✓ 不丢 ✗）
  └─ 产出三堆：cards（进游戏）/ notes（说明）/ unparsed（待补 ✓ 必须为 0 才算全支持）
  └─ [面板] unit_editor_panel.gd「导入天赋表…」→ 写 data/cards/*.tres（同名跳过不覆盖 ✗）
```

### 18.2 十条边界（改之前必读）

1. **解析器是纯函数** ✓（无副作用、不写盘、不碰场景树）—— 所以能 `--script` / 场景两种方式验；
   但它会 `load()` 效果脚本 → **`--script` 模式没有 autoload** ✗（`GrantCardEffect` 等引用 `GameManager`）→ 真实表验收必须用**场景模式**（`tools/probe_real_scene.tscn`）。
2. **没写 `unlock_rule` 的卡回退老逻辑**（系列张数）✓ —— 现有 61 张 `.tres` 一个字节不用改 ✓。
3. **解锁「去向」写死在规则里**（`goes_to_pool()` / `grants_directly()`）✓ 而不是调用方判断 ✗ —— 新增 Kind 只加数据。
4. **重评估是事件驱动**（获得卡 / 击杀 / 波次开始 / 波次结算）✓ 不逐帧 ✗ —— 61 张 × 字典查找 ≈ 5µs。
5. **`ever_owned` 不是 `cards`** ✓ —— 进化会把卡从 `cards`/`removed_cards` 删掉，用「当前拥有」判会让旧卡**回池** ✗。
6. **`grant_card` 是获得卡唯一入口** ✓（UI 直接 `talent_slot.add_card` ✗）—— 它负责记曾拥有 + 卡身 actions + 解锁重评估。
7. **临时 buff 走独立通道** ✓ —— 不能复用 ONCE/TOGGLE（卡来源 INHERIT 会判成 TOGGLE ✗ 语义就错了）。到期 = 删容器 key + `_recalc()`。
8. **stat_block 不依赖 GameManager** ✓ —— 层数由调用方放进 `CTX_CARD_LAYERS`；随机一律走 `Rng` ✓（联机只改一处）。
9. **一切随机走 `Rng`** ✓（暴击/闪避/抽卡/词缀/发牌/概率解锁）—— 联机时 Host 播种或 Host 掷骰。
10. **导入结果的第三堆**：`notes`（说明文字）**不是丢弃** ✓；`unparsed`（待补）**必须为 0 才算全支持** ✓ 当前 61 张表 = 32 条待补。

### 18.3 联机影响（合作 PvE）

- **天赋池 / 已拥有 / 计数器 / 规则标记全部每玩家独立** ✓ → 解锁与抽卡**不需要同步** ✓；
- **概率类**（随机给卡 / 概率解锁 / 5 选 1）→ 走 `Rng` ✓ → 联机时 Host 定序或广播种子 ✓；
- **共享事件**（击杀 / 波次 / 连胜 / 进攻怪）→ 必须 Host 权威 ✓（Phase 2 联机那一刀统一处理）；
- **限量卡**（全场 N 张）→ 需全局计数 ✓ 目前**未实现** ✗（用户已定义概念 ✓）。

---

## 十九、战斗流程（第十七刀 · 2026-10-24 重做）

> 用户拍板的**完整循环** ✓。旧版「基地有血条 / 游侠模式 / 救援窗口」**全部作废** ✗。
> 实现入口 ✓：`GameManager.on_round_end()` / `apply_round_failure()` / `WaveManager` 状态机

### 19.1 循环

```
备战 120 秒（PREP_SECONDS ✓）
  └ 全体玩家点「准备就绪」→ 提前开波 ✓（PlayerData.ready_for_next_wave / WaveManager.all_players_ready()）
战斗
  ├ 敌人从地图边缘固定位置出场 ✓ —— **无固定路线** ✗，按 hunt_radius(3000) 索敌前进 ✓
  ├ 攻击索敌仍走 aggro_radius(400) ✓（用户：「索敌不变」✓）
  ├ 我方杀光全部敌人 → 回合胜利 ✓
  └ 我方战斗单位（兵+塔+英雄 ✓ **不含无敌基地** ✗）全灭 → 回合失败 ✓
	  扣血 ✓ 普通回合 = 敌人存活×1 + 波数（只扣自己 ✓）；Boss 回合 = 全体各扣波数 ✓
	  判定间隔 1 秒（ROUND_CHECK_INTERVAL ✓ —— **不是性能优化** ✗ 是容错 ✓）
回合结束（on_round_end(reason) ✓ 胜负都走 ✓）
  ├ 清场：enemies + bosses 全 queue_free ✓
  ├ 英雄原地复原：Hero.revive_in_place() ✓
  └ 兵/塔原地重建：revive_graveyard() ✓（死亡时 record_dead_unit() 记录 ✓）
玩家生命值归零 → game_over ✓
```

### 19.2 关键约束

1. **基地 = 无敌出兵点** ✓ —— `Base.invincible = true` 默认 ✓ 没血条/没攻击/不被打/不吸引仇恨/不参与失败 ✓
   旧版本保留 ✓：`invincible = false` 即恢复旧行为 ✓（其他模式可用 ✓）。
2. **失败只有一条路径** ✓ —— 玩家生命值 ✓；**救援窗口已停用** ✗（否则两条路径打架 ✗）。
3. **英雄没有等待救援的复活** ✗ —— 只有「回合结束复原」✓ + 「原地复活类技能/天赋」✓。
4. **兵/塔必须记录才能复原** ✗ —— 它们死亡时 `queue_free` ✓ 节点没了 ✓ → 死亡记录（白板+位置+归属+父节点 ✓）是唯一办法 ✓。
5. **部署点 = 集结点** ✓ **不改** ✗ —— 仍是「点基地 → 右键选点」✓（`Base.rally_point` ✓）。
6. **四个开关** ✓：`hunt_enabled` / `auto_revive_enabled` / `rescue_window_enabled` / `Base.invincible`
   都为了**旧自检与其他模式**保留旧行为 ✓ —— 新流程下默认走新逻辑 ✓。
