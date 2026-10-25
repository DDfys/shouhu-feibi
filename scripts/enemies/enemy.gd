# scripts/enemies/enemy.gd
# 怪物实体 —— 第一刀「实体 + 生成 + 移动」；第二刀「索敌最近的英雄」；第三刀「攻击 + 死亡」。
#
# 【怪物不接入 StatBlock】——这条最容易被下一轮写错，动手前先读：
#   数值只在生成时从 EnemyData 抄到实例变量上，之后**不再重算**。
#   不走 StatBlock.apply()、不写 HeroProgress 台账、不构造 unit_context。
#   攻击力 / 防御 / 攻速 / 射程都是抄来的固定值；伤害公式在 Combat.damage()。
#
# 【目标】分三档，**同档取最近**（group + 距离比较，不用 Area2D）：
#     ① heroes（英雄）→ ② soldiers（兵）→ ③ building（基地 / 塔）
#   第十一刀加的中间档：兵是「移动的防线」，怪必须会打它 ——
#   否则兵是个**没人还手的沙包**（只挡路、不掉血），设计上不成立。
#   英雄仍然永远优先于兵、兵优先于建筑（DESIGN §四.2「英雄优先于建筑」的延伸）。
#   进入 attack_range → **停下再打**（第二刀就定死了"进 range 停下"，不要边追边打）。
#
# 【本刀边界】不死亡动画、不掉落实体、不暴击、不穿甲、不受卡牌影响、不区分玩家归属。
#   Hurtbox / Hitbox / SenseArea 仍然没有 —— 攻击是直接调对方的 take_damage()。
#
# 【碰撞层】敌方单位 = 层 4。注意 Godot 的 collision_layer 是**位掩码**：
#   层 N 对应 2^(N-1)，所以「层 4」在 .tscn 里写的是 collision_layer = 8
#   （写 4 会落到层 3「友方单位」）。运行时按层号判断用 get_collision_layer_value(4)。
class_name Enemy
extends CharacterBody2D

const GROUP_HEROES := "heroes"
const GROUP_SOLDIERS := "soldiers"   # 兵（第十一刀）：怪物索敌的**第二档**
const GROUP_ENEMIES := "enemies"   # 英雄自动索敌用，与 heroes 对称
const GROUP_BUILDINGS := "building"  # 前两档都没有时的退而求其次目标（基地 / 塔）
const GROUP_BOSSES := "bosses"       # Boss：HUD 血条订阅 boss_* 信号，不轮询这个组

# ---------- 战斗机制（第十二刀）：通用容器，**没有 Boss 专属机制** ----------
# 条件效果的检查节拍（秒）：TIME_AFTER 类条件**每秒检查一次**（累加形式，与 _attack_cd 同性质，
# 不用 Timer 节点 —— 见 ARCHITECTURE §十七：新效果来源是「新的写入方」，不是新的计时机制）。
const COND_CHECK_INTERVAL := 1.0

# 占位贴图的显示边长。现有 icon（a123.png）是 1536×1536 —— 不缩放的话一张贴图铺满整个屏幕。
# 与 hero.gd 的 DEBUG_SPRITE_SIZE 必须保持一致。
const DEBUG_SPRITE_SIZE := 48.0
# Boss 的占位贴图边长：**明显更大**，真机一眼能认出「第 10 波来的这只不一样」。
const DEBUG_SPRITE_SIZE_BOSS := 110.0
# Boss 的点选 / 右键命中半径下限：体型大，按普通怪的 20 会点不中。
const BOSS_PICK_RADIUS := 40.0

@export var enemy_data: EnemyData         # 白板：所有数值的唯一来源
@export var arrive_radius: float = 4.0    # 停距下限（像素）
@export var pick_radius: float = 20.0     # 右键点选的命中半径（SelectionController 用）

# 从 EnemyData 抄来的实例值。本刀不重算，所以是普通变量，不是 StatBlock。
var max_hp: float = 0.0
var current_hp: float = 0.0
var move_speed: float = 0.0
var attack_power: float = 0.0
var defense: float = 0.0
var attack_range: float = 0.0
var gold_drop: int = 0
var exp_drop: int = 0
var icon: Texture2D = null

# 仇恨半径：行军路上「撞见」敌人的距离（见 EnemyData.aggro_radius 的注释）。
var aggro_radius: float = 400.0
var leash_radius: float = 600.0

# 【行军模型（第七刀重做）】怪物出生时就知道自己该打哪个基地：
#   · destination = 行军目的地（那个基地）。它**不受仇恨半径限制** —— 是路线终点，不是「察觉到的东西」。
#   · march_path  = 途经点（本刀留空 → 等价于直接朝目的地直线走）。
#     等地形进来时，只要往这里塞点，怪就会依次走过去，**移动逻辑不用改**。
#   · 路上进入 aggro_radius 的敌人会被锁定；跑出 leash_radius 就放掉，回去继续行军。
# 注：击杀归属（last_hit / last_hitter）已删除 —— 经验由 GameManager 按死亡位置半径分发。
var destination: Node2D = null
var march_path: Array[Vector2] = []
# 【批 2 · 2026-10-24 用户】取消**固定路线** ✗ → 出厂后**索敌前进** ✓
#   `hunt_radius` = **超大**移动索敌半径 ✓（用户：「给个超大仇恨范围就行」✓）
#   ⚠️ **攻击索敌仍是 `aggro_radius` 400** ✓ —— 用户明确「索敌不变」✓ 两者别混 ✗
#   `march_path` / `destination` **保留字段** ✓ 但批 2 起**不再参与**移动 ✗（其他模式可能还用 ✓）
var hunt_radius: float = 3000.0
# true = **批 2 新行为**（出厂索敌 ✓ 不看途经点 ✗）✓ 默认
# false = **旧行为**（走 `march_path` 途经点 ✓ 终点 = `destination` ✓）—— 旧自检用它 ✓ 其他模式也可能用 ✓
var hunt_enabled: bool = true
var _path_index: int = 0
var _locked_target: Node2D = null

# 到位即停的距离。怪和英雄之间没有碰撞（mask 只有地形），所以必须自己留停距，
# 否则会直接走进英雄身体里。
# 【已拆干净】（第十六刀收尾批 ✓）两件事分开了：
#    · 「站位/停距」= `EnemyData.standing_distance` ✓（走位参数 ✓ 0 = 沿用旧行为 = max(到位距离, 射程) ✓）
#    · 「攻击射程」= `UnitData.attack_range` ✓（能不能打到 ✓）
#    老代码把两者当同一件事 ✗ 结果是「射程越远的怪停得越远」✓ 现在远程怪可以「站近打远」✓
var stop_distance: float = 0.0

var _attack_interval: float = INF   # INF = 不攻击（攻速 <= 0）
var _attack_cd: float = 0.0
var _dead: bool = false

# ---------- Boss（第十一刀）----------
# 由 EnemyData.tier 决定（这是 tier 字段的**第一个消费者**）。
# Boss 与非 Boss 的差别只有三件事：入 bosses 组、发 boss_* 信号（HUD 血条）、占位贴图更大。
# **阶段转换 / 狂暴 / 词缀不做**（DESIGN §四.4 那套属于「战斗机制」那一刀）。
var is_boss: bool = false
var _last_boss_hp: int = -1

# ---------- 战斗机制（第十二刀）：属性层 + 运行时容器 ----------
# 【属性层】怪物是**第三条消费者路径**（英雄 / 兵塔 / 怪物）：白板 + 效果来源 → 最终值。
var stats: StatBlock = StatBlock.new()
# 生成时抽到的词缀（无条件 CardEffect）。白板 passive_effects 不复制进来，两者各自一条来源 uid。
var _affix_effects: Array[CardEffect] = []
# 运行时效果容器：key = 来源 uid，value = Array[CardEffect]（条件效果触发后写进这里）。
#   cond:* —— 单位自身的条件：**一次性、永久**，写入后永不清理（「已触发」= key 存在）
#   card:* —— 卡带来的条件：持续判定，由**玩家单位**侧每次重算重建（怪物没有天赋格，不会出现）
var active_effects: Dictionary = {}
# 存活秒数：**节点自记、累加 delta**，不用墙钟（暂停 / 时间缩放 / headless 快跑下都跟游戏时间一致）。
var alive_time: float = 0.0
var _cond_tick: float = 0.0
# 上次做条件检查时的存活秒数（TIME_AFTER 的「上一跳值」，窗口 = [上次检查, 现在]）
var _last_cond_time: float = 0.0
# 有没有条件效果可查（没有 → take_damage / 每帧 tick 里零开销跳过，普通怪与第十一刀行为逐字一致）
var _has_conditions := false

# ---------- 光环（第十三刀）----------
# 与英雄同一套：持有光环的怪每 0.25 秒把效果写进范围内的目标（faction_filter 决定写谁）。
var _aura_emitter: AuraEmitter = null

# 技能（第十五刀批次 C 起有；U2-改后改用**通用能力** UnitSkills）—— 与 UnitStats 同构，
# 塔 / 兵 / 基地 / 怪 共用一份实现（怪的自动施放也在里面）✓
var _unit_skills := UnitSkills.new()

@onready var attack_line: Node2D = get_node_or_null("AttackLine")
@onready var selection_ring: Node2D = get_node_or_null("SelectionRing")

var _cond_runner: ConditionRunner = null   # 【批 14-B】条件效果（五类单位共用对象 ✓ 怪的路径也迁过来了 ✓）
var _cond_last_ratio: float = 1.0

func _ready() -> void:
	# War3 式俯视角，和 hero.gd 保持一致（不要用默认的 Grounded）
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	# 入组写在代码里：英雄靠 "enemies" 组做自动索敌，与 hero.gd 的 "heroes" 组对称
	add_to_group(GROUP_ENEMIES)
	add_to_group("units_all")   # 吃属性层的单位（第十三刀：光环 / 技能按这个组查范围）
	# 【怪可点选（用户拍板）】war3 里敌方单位也能点选 —— 看得到它的技能与属性，**但指挥不动** ✓
	#   为什么指挥不动是**天然**的：所有下令入口都靠能力判定（move_to / attack_order / attack_move_to），
	#   怪一个都没有 → 右键与攻击移动对它自动无效 ✓ 不需要额外的「这是不是敌人」判断 ✓
	add_to_group("selectable")

	if enemy_data == null:
		push_warning("[Enemy] enemy_data 为空：数值全为 0，只会原地不动")
		return

	# 非属性字段照旧抄一次（这些不进属性层）
	gold_drop = enemy_data.gold_drop
	exp_drop = enemy_data.exp_drop
	aggro_radius = enemy_data.aggro_radius
	leash_radius = enemy_data.leash_radius
	icon = enemy_data.icon
	# tier 的唯一消费者在这里（在此之前 tier 是个没人读的字段）
	is_boss = enemy_data.tier == EnemyData.EnemyTier.BOSS
	# 【批 14-B】条件副手就位（判定与写容器全在 ConditionRunner ✓ 本文件不再写第二份 ✗）
	_cond_runner = ConditionRunner.new()
	_cond_runner.setup(self)
	_cond_last_ratio = 1.0

	# ---------- 战斗机制（第十二刀）----------
	# 属性**不再「抄一次就固定」**：走 StatBlock（白板 + 出厂被动 + 词缀 + 运行时容器 → 最终值）。
	# 顺序：先抽词缀（生成时定死）→ 再算属性（此时数值已含出厂被动与词缀）→ 最后**满血出场**。
	_affix_effects = _draw_affixes()
	_has_conditions = not enemy_data.conditional_effects.is_empty()
	_setup_auras()
	_setup_skills()
	recalculate_stats()
	current_hp = max_hp

	# 表现：优先用 EnemyData.model_scene；没有就退回 icon 占位
	if enemy_data.model_scene != null:
		add_child(enemy_data.model_scene.instantiate())
	elif icon != null:
		# 占位用，**不属于战斗逻辑**：只是让调试时肉眼能看见怪在走。
		# 真正的外观走 model_scene；icon 本身是给 UI / 图鉴用的。
		# 必须缩放：icon 是 1536×1536，不缩会铺满整个屏幕。Boss 用更大的边长。
		var placeholder := Sprite2D.new()
		placeholder.name = "DebugIconPlaceholder"
		placeholder.texture = icon
		var want: float = DEBUG_SPRITE_SIZE_BOSS if is_boss else DEBUG_SPRITE_SIZE
		var tex_w := float(icon.get_width())
		if tex_w > 0.0:
			var s := want / tex_w
			placeholder.scale = Vector2(s, s)
		add_child(placeholder)

	# 【出生就分配好打哪个基地】DESIGN §四.2。没显式指定时自动认领场景里的第一个建筑。
	# 单机只有一个基地，所以这就是「目标分配」的全部；多玩家时由 SpawnGate 显式绑定。
	if destination == null:
		destination = get_tree().get_first_node_in_group(GROUP_BUILDINGS) as Node2D

	# Boss 报到：进组（便于统计 / 调试）+ 广播（HUD 血条靠它显示），并发一次满血。
	# 【不改敌人 AI 的任何一条】Boss 照样走行军模型、照样撞见谁打谁、照样是普通怪的处理路径。
	if is_boss:
		add_to_group(GROUP_BOSSES)
		pick_radius = maxf(pick_radius, BOSS_PICK_RADIUS)
		EventBus.boss_spawned.emit(self)
		_broadcast_boss_hp()

	_debug_report()

# 调试显示：把「层号 + 层名 + 抄来的数值」打出来，验收靠它，不靠猜
func _debug_report() -> void:
	print("[Enemy] %s  layer=%s  mask=%s  hp=%.1f/%.1f atk=%.1f def=%.1f speed=%.1f 停距=%.1f 攻速间隔=%.3f"
		% [name, describe_layers(collision_layer), describe_layers(collision_mask),
		   current_hp, max_hp, attack_power, defense, move_speed, stop_distance, _attack_interval])
	# 战斗机制摘要（第十二刀）：只在真有配置时打，普通怪不刷屏
	if _has_conditions or not _affix_effects.is_empty():
		print("[Enemy] %s 战斗机制：阵营=%d 条件=%d 词缀=%d 容器=%s"
			% [name, enemy_data.faction, enemy_data.conditional_effects.size(),
			   _affix_effects.size(), active_effects.keys()])

# 把位掩码翻译成「层号「层名」」列表。层名从项目设置读，代码里不写死层名字符串。
static func describe_layers(mask: int) -> String:
	var s := ""
	for i in range(1, 33):
		if mask & (1 << (i - 1)) != 0:
			var lname := str(ProjectSettings.get_setting("layer_names/2d_physics/layer_%d" % i, "<未命名>"))
			if s != "":
				s += "|"
			s += "%d「%s」" % [i, lname]
	return s if s != "" else "无"

# ---------- 索敌 / 行军（group + 距离比较，不用 Area2D）----------

# 【出生就分配好打哪个基地】DESIGN §四.2。也可以由 SpawnGate 显式绑定（多玩家时用）。
func bind_destination(base: Node2D) -> void:
	destination = base

# 行军途经点。本刀留空（= 直接朝目的地直线走）；地形进来时往这里塞点即可，移动逻辑不用改。
func set_march_path(points: Array[Vector2]) -> void:
	march_path = points.duplicate()
	_path_index = 0

# 路上「撞见」的敌人：aggro_radius 内最近的。
# **英雄优先于建筑** —— 同处半径内时建筑永远排后面（不是按距离混合排序）。
# 【兵海·8 帧错相搜敌】（第十六刀收尾批补 A.4 的**怪侧** ✓ 之前只接了兵 ✓）
#   ⚠️ **只限流「重新搜最近」这一步** ✗：锁定目标的即时反应（R14 / H7）一个字没动 ✓ ——
#       `_valid_locked()` 仍然每帧跑 ✓，锁定的目标一旦无效 / 跑出半径立刻解锁 ✓。
#   原本每帧 3 次全组扫描（英雄→兵→建筑）✗；现在按 `instance_id % 8` 错相 ✓ 每 8 帧才重搜一次 ✓
var _acq_slots: Array = [null, null, null]     # 三个档位各一个缓存（英雄 / 兵 / 建筑 ✓）

# 缓存的候选每帧做**廉价校验**（无效 / 已死 / 移出组 / 超出撞见半径 → 立刻作废 ✓ 不等 8 帧 ✗）
func _candidate_ok(t, group: String) -> bool:
	if t == null or not is_instance_valid(t):
		return false
	if t.has_method("is_dead") and t.is_dead():
		return false
	if not t.is_in_group(group):
		return false
	return global_position.distance_to((t as Node2D).global_position) <= aggro_radius

func _nearest_throttled(group: String, slot: int) -> Node2D:
	Crowd.acq_checks += 1
	var cached = _acq_slots[slot]
	if cached != null and not _candidate_ok(cached, group):
		cached = null
		_acq_slots[slot] = null
	if cached != null:
		return cached
	if not Crowd.stagger_ok(self):
		return null                    # 没到相位：这一帧不重搜 ✓
	Crowd.acq_searches += 1
	_acq_slots[slot] = _nearest_in_group(group, aggro_radius)
	return _acq_slots[slot]

# ⚠️ **英雄档不准上节流** ✗ —— 实测：给它加 8 帧错相后，E4 / H6 / R3 / R14 四条老检查全红 ✓：
#   R14 要求「目标跑出 leash → **1 个物理帧**内放掉并回去行军」✓、R3 要求「英雄进半径**立刻**接管」✓。
#   节流会让怪最多 8 帧拿不到新目标 → 这些**已拍板的行为**被破坏 ✗。
#   ✅ 所以：**英雄档每帧照旧** ✓、**只把「兵 / 建筑」两档限流** ✓ —— 而兵海要治的正是**兵**这一档 ✓
#      （200v200 里最贵的也是它 ✓：英雄通常只有 1~3 个 ✓）。
func nearest_hero() -> Node2D:
	return _nearest_in_group(GROUP_HEROES, aggro_radius)

# 第二档：兵。**英雄永远优先**，所以这个函数只在"没有英雄可打"时才被 pick_target 采用。
func nearest_soldier() -> Node2D:
	return _nearest_throttled(GROUP_SOLDIERS, 1)

# 路上撞见的建筑。**注意它不包含「行军目的地」** —— 目的地是路线终点，见 _march_goal()。
# 这个函数只回答「半径内有没有别的建筑值得顺手打」。
func nearest_building() -> Node2D:
	return _nearest_throttled(GROUP_BUILDINGS, 2)

# 组内最近的有效目标（跳过已死的）。用 group + 距离比较，**不用 Area2D**：
# 怪和英雄之间没有碰撞体关系，用传感器反而是另一套要维护的东西。
func _nearest_in_group(group: String, max_dist: float) -> Node2D:
	var best: Node2D = null
	var best_d := INF
	for n in get_tree().get_nodes_in_group(group):
		if not (n is Node2D) or not is_instance_valid(n):
			continue
		if n.has_method("is_dead") and n.is_dead():
			continue
		# 【批 1】无敌单位**不吸引仇恨** ✓（基地 = 无敌出兵点 ✓ 用户明确 ✓）
		#   ⚠️ 不能写 `bool(n.get(...))` ✗ —— 没有该属性的节点返回 null ✓ `bool(null)` 在 GDScript 4 里**报错** ✗
		var inv_p = n.get("invincible")
		if inv_p != null and bool(inv_p):
			continue
		var d: float = global_position.distance_to((n as Node2D).global_position)
		if d <= max_dist and d < best_d:
			best_d = d
			best = n
	return best

# 锁定是否仍然有效。四个条件缺一不可：
#   ① 节点还在   ② **仍然属于敌方组**（英雄 / 兵 / 建筑）   ③ 没死   ④ 还在 leash_radius 内
# 【② 为什么必须有】锁定缓存的是节点引用。如果只判「还在 leash 内」，
#   一个被移出 heroes 组的目标会被一直追着打 —— "场上已经没英雄了"这个事实反映不到锁定上。
func _valid_locked() -> bool:
	if _locked_target == null or not is_instance_valid(_locked_target):
		return false
	if not (_locked_target.is_in_group(GROUP_HEROES) or _locked_target.is_in_group(GROUP_SOLDIERS)
			or _locked_target.is_in_group(GROUP_BUILDINGS)):
		return false
	if _locked_target.has_method("is_dead") and _locked_target.is_dead():
		return false
	return global_position.distance_to(_locked_target.global_position) <= leash_radius

# 路上撞见并**锁定**的敌人（没有就是 null）。基地作为「行军终点」不在这里，见 _march_goal()。
#
# ① 锁定仍有效 → 继续打它（不来回切目标）；
#    **但如果锁的是建筑、而英雄或兵进了 aggro_radius，他们立刻接管** —— 档位永远高于建筑。
# ② 否则重新找：aggro_radius 内最近的英雄 → 没有英雄再找兵 → 都没有才找建筑。
func pick_target() -> Node2D:
	if _valid_locked():
		if _locked_target.is_in_group(GROUP_BUILDINGS):
			var h := nearest_hero()
			if h != null:
				_locked_target = h
			else:
				var s := nearest_soldier()
				if s != null:
					_locked_target = s
		return _locked_target
	_locked_target = null
	_locked_target = nearest_hero()
	if _locked_target == null:
		_locked_target = nearest_soldier()
	if _locked_target == null:
		_locked_target = nearest_building()
	return _locked_target

# 行军目标：**先走完途经点，再打目的地（基地）**。
# 返回 {pos: Vector2, node: Node2D|null}；node 为空表示「只是路过」。空字典 = 无处可去。
#
# **目的地不受 aggro_radius 限制** —— 它是路线终点，不是「察觉到的东西」。
# 早先版本把它也罩进仇恨半径，结果出怪口到基地 1265 > 1200，怪连基地都看不见、原地发呆。
# 【批 6.5 · 2026-10-24】**索敌节流** ✓（性能 ✓）
#   原来：每只怪**每帧**扫 3 个组 ✓ → 400 怪 × 400 单位 ≈ **16 万次/帧** ✗
#   实测（tools/bench_units）：**400 单位 26.8 ms/帧 = 60fps 预算的 161%** ✗ 跑不动
#   现在：**目标缓存 + 每 10 帧重算** ✓ → 目标没了/死了/跑出 hunt_radius 才**立刻**重算 ✓
#   ⚠️ 目标位置**每帧读活的** ✓（缓存的是节点引用 ✓ 不是坐标 ✗）→ 目标移动照样跟着走 ✓
const HUNT_REFRESH_FRAMES := 10
var _hunt_target: Node2D = null
var _hunt_tick: int = 0

func _march_goal() -> Dictionary:
	# 【批 2 · 2026-10-24 用户拍板】**固定路线退役** ✗（途经点不再走 ✓ 基地不再是终点 ✓）
	#   ⚠️ `hunt_enabled = false` 时**恢复旧行为** ✓（走途经点 + 终点 ✓ 旧自检/其他模式用 ✓）
	if not hunt_enabled:
		return _march_goal_legacy()
	#   新规则 ✓：在 `hunt_radius`（超大 ✓）内找**最近的我方单位**（英雄/兵/建筑 ✓ 跳过无敌 ✗）→ 走过去
	#   ⚠️ 攻击索敌仍走 `aggro_radius` 400 ✓（`pick_target` 不变 ✓）
	_hunt_tick += 1
	if _hunt_target == null or _hunt_tick >= HUNT_REFRESH_FRAMES:
		_hunt_tick = 0
		if not _valid_hunt_target():
			_hunt_target = _find_hunt_target()
	if _hunt_target == null:
		return {}   # 附近没有我方单位 → 停下（原地待命 ✓）
	return {"pos": _hunt_target.global_position, "node": _hunt_target}

# 缓存的目标是否还能用 ✓（免得追一个已死/无敌/跑远的 ✗）
func _valid_hunt_target() -> bool:
	if _hunt_target == null or not is_instance_valid(_hunt_target):
		return false
	if _hunt_target.has_method("is_dead") and _hunt_target.is_dead():
		return false
	var inv = _hunt_target.get("invincible")
	if inv != null and bool(inv):
		return false
	return global_position.distance_to(_hunt_target.global_position) <= hunt_radius

# 真正扫全表的**唯一**地方 ✓（现在每 10 帧才跑一次 ✓ 而不是每帧 ✗）
func _find_hunt_target() -> Node2D:
	var best: Node2D = null
	var best_d := INF
	for grp in [GROUP_HEROES, GROUP_SOLDIERS, GROUP_BUILDINGS]:
		for n in get_tree().get_nodes_in_group(grp):
			if not (n is Node2D) or not is_instance_valid(n):
				continue
			if n.has_method("is_dead") and n.is_dead():
				continue
			# ⚠️ 不能 `bool(...)` —— 没该属性返回 null ✓ GDScript 4 会报错 ✗
			var inv = n.get("invincible")
			if inv != null and bool(inv):
				continue
			var d: float = global_position.distance_to((n as Node2D).global_position)
			if d <= hunt_radius and d < best_d:
				best_d = d
				best = n
	return best
# 供自检 / 调试查询：当前是否「不需要移动」（没得去，或者已经到了）。
# **不是锁死的状态** —— 目标走开了它会变回 false。
# 【批 2】旧运送逻辑（hunt_enabled = false 时用 ✓）—— 原样保留 ✓ 不改一行 ✗
func _march_goal_legacy() -> Dictionary:
	while _path_index < march_path.size():
		var wp: Vector2 = march_path[_path_index]
		if global_position.distance_to(wp) <= arrive_radius * 2.0:
			_path_index += 1
			continue
		return {"pos": wp, "node": null}
	var inv_d = destination.get("invincible") if destination != null else null
	if inv_d != null and bool(inv_d):
		return {}
	if destination != null and is_instance_valid(destination) and destination.is_in_group(GROUP_BUILDINGS) \
			and not (destination.has_method("is_dead") and destination.is_dead()):
		return {"pos": destination.global_position, "node": destination}
	return {}

func has_arrived() -> bool:
	var t := pick_target()
	if t != null:
		return global_position.distance_to(t.global_position) <= stop_distance
	var mg := _march_goal()
	if mg.is_empty():
		return true
	# 途经点按「走到就算到」，打目的地才用停距 —— 和 _physics_process 保持一致
	var reach: float = stop_distance if mg["node"] != null else arrive_radius * 2.0
	return global_position.distance_to(mg["pos"]) <= reach

# _dead 兜住「同一帧被多个英雄打死」：保证 enemy_died 只发一次、queue_free 只调一次。
# 死亡后 queue_free 是**延迟**释放，这一帧里 is_instance_valid 仍为 true —— 自检要注意。
func is_dead() -> bool:
	return _dead

# Boss 血条广播：只在**整数位变化**时发（与 Base._broadcast_hp 同款，避免每帧刷信号）。
# 非 Boss 直接返回 —— 普通怪不进血条，不发无用信号。
func _broadcast_boss_hp() -> void:
	if not is_boss:
		return
	var ihp := int(ceil(current_hp))
	if ihp == _last_boss_hp:
		return
	_last_boss_hp = ihp
	EventBus.boss_hp_changed.emit(self, maxf(0.0, current_hp), max_hp)

# ---------- 受击与死亡 ----------

# 【第七刀】不再收 attacker —— 击杀归属改成「死亡位置半径内的所有英雄全额得经验」，
# 由 GameManager 订阅 enemy_died 后分发。怪自己不碰 GameManager、也不碰英雄。
# 【伤害结算层】`source` = 伤害来源（反伤要用它打回去 ✓ 不填也不报错 ✓ 兼容旧调用 ✓）

# 【暴击飘字】（第十六刀收尾批 ✓ 批 1 留的边界）暴击 = 橙红 + 更大 ✓ 非暴击沿用原样 ✓
#   ⚠️ 表现层 ✓：只决定飘字长什么样 ✗ **不参与任何结算** ✓
func _spawn_damage_number(amount: float, is_crit: bool) -> void:
	if is_crit:
		DamageNumber.spawn(get_parent(), global_position + Vector2(0, -18), amount, Color(1.0, 0.42, 0.15), 1.35)
	else:
		DamageNumber.spawn(get_parent(), global_position + Vector2(0, -18), amount)

func take_damage(amount: float, source = null, is_crit: bool = false) -> void:
	if _dead:
		return
	var prev_ratio := hp_ratio()
	current_hp -= amount
	_spawn_damage_number(amount, is_crit)
	_broadcast_boss_hp()
	if current_hp <= 0.0:
		die()
		return
	# 条件效果（第十二刀）：HP_BELOW 类条件挂在**血量真正变化的地方** —— 事件驱动、零每帧开销。
	# 普通怪没配条件（_has_conditions = false）→ 直接跳过，与第十一刀行为逐字一致。
	if _has_conditions:
		_check_conditions(EffectCondition.TriggerType.HP_BELOW, prev_ratio)

# 【治疗】与 `take_damage` 对称的一条路 ✓（接口先留好 ✓ 牧师只奶友方 ✓ 夹血上限 ✓ 绿字 ✓）
func heal(amount: float, source = null) -> void:
	if _dead or amount <= 0.0:
		return
	var mx: float = stats.get_final(StatBlock.StatType.MAX_HP)
	current_hp = minf(current_hp + amount, mx)
	DamageNumber.spawn(get_parent(), global_position + Vector2(0, -18), amount, Color(0.55, 1.0, 0.62))
	_broadcast_boss_hp()

# 死亡：只发信号 + 从场景移除。
#   · 不碰 PlayerData.gold / 经验（都由 GameManager 订阅信号后处理）
#   · 不掉落实体（信号里已经带了位置，将来要做再消费）
#   · _dead 兜住"同一帧被多个英雄打死"的重复触发，保证信号只发一次
# ---------- 光环（第十三刀）----------

func _setup_auras() -> void:
	if enemy_data == null or enemy_data.auras.is_empty():
		return
	_aura_emitter = AuraEmitter.new()
	_aura_emitter.setup(self, enemy_data.auras)

# 死亡 / 移出场景：主动把写出去的 key 全部撤回（否则目标永久吃加成）
# ---------- 技能（第十五刀批次 C 起有；U2-改后改用**通用能力** UnitSkills）----------

# 从白板读技能清单建技能书（白板没写就是零开销）。自动施放、冷却、清场均在那份通用实现里 ✓
func _setup_skills() -> void:
	_unit_skills.setup(self, enemy_data)

# 【统一访问器（第十五刀 U2-改）】命令卡 / 面板只问能力，**不问「你是什么类型」**：
#   · `unit_data()`   —— 它的白板（技能 / 光环 / 能造什么，全在这一份数据里）
#   · `unit_owner_id()` —— 谁的单位（决定命令卡能不能点：不是你的单位照样显示，只是置灰 ✓ war3 同款）
func unit_data() -> UnitData:
	return enemy_data

# 怪**不属于任何玩家**（enemy.gd:427 的 stats 上下文也是这么传的：owner/source 都传 -1）→
# 命令卡照样显示它的技能（war3 里选中敌方单位也看得到），只是 `-1 != 本地玩家` ⇒ 全部置灰、不可操作 ✓
func unit_owner_id() -> int:
	return -1

# 条件效果的行为对象（批 14-B）：攻击前钩子/自检都要它 ✓ 有了它**怪的 CHARGE 也能用** ✓
func condition_runner() -> ConditionRunner:
	return _cond_runner

func skill_book() -> SkillBook:
	return _unit_skills.book

# 选中圈只表现（谁被选中在 SelectionController 里定）—— 与 hero/soldier/tower/base 同一套 ✓
func set_selected(v: bool) -> void:
	if selection_ring != null:
		selection_ring.visible = v

func is_selected_visible() -> bool:
	return selection_ring != null and selection_ring.visible

func _clear_auras() -> void:
	if _aura_emitter != null:
		_aura_emitter.clear_all()

func die() -> void:
	if _dead:
		return
	_dead = true
	_clear_auras()   # 死亡立刻撤光环（这个节点马上 queue_free
	_unit_skills.clear_all()   # 技能同理：把 skill:* 撤掉，但清场要走主动路径，见 Z3）
	# Boss：先把血条收到 0，再宣告死亡。HUD 靠这两个信号决定「显示 / 隐藏」——
	# 它不轮询场景树（queue_free 之后节点就没了，轮询会解引用已释放对象）。
	if is_boss:
		_last_boss_hp = 0
		EventBus.boss_hp_changed.emit(self, 0.0, max_hp)
		EventBus.boss_died.emit(self)
	# **一个死亡信号带全信息**：金币、经验、位置。经验的分发在 GameManager 里做。
	EventBus.enemy_died.emit(gold_drop, exp_drop, global_position)
	remove_from_group("selectable")   # 尸体不该还能被点中（与 hero.gd 的死亡退组同一口径）✓
	queue_free()

# 移出场景（被打死 queue_free / 关卡切换）：把写出去的光环 key 撤回。
func _exit_tree() -> void:
	_clear_auras()
	_unit_skills.clear_all()

# ---------- 属性层（第十二刀：怪物成为第三条消费者路径）----------
# 三条消费者路径：英雄（HeroProgress）/ 兵与塔（UnitStats）/ **怪物（本文件）**。
# 怪物这条的特点：**没有天赋格、没有等级、没有台账**，效果只来自三处 ——
#   出厂被动（白板）+ 生成时抽到的词缀（无条件 CardEffect）+ 运行时容器 active_effects。

# 白板：直接读 EnemyData。**不含力敏智** —— 怪物没有力敏智（与兵 / 塔一致）。
func base_stats() -> Dictionary:
	return {
		StatBlock.StatType.MAX_HP: enemy_data.max_hp,
		StatBlock.StatType.HP_REGEN: 0.0,
		StatBlock.StatType.ATTACK: enemy_data.attack,
		StatBlock.StatType.DEFENSE: enemy_data.defense,
		StatBlock.StatType.MOVE_SPEED: enemy_data.move_speed,
		StatBlock.StatType.ATTACK_SPEED: enemy_data.attack_speed,
		StatBlock.StatType.ATTACK_RANGE: enemy_data.attack_range,
		StatBlock.StatType.SKILL_DAMAGE: 0.0,
		StatBlock.StatType.COOLDOWN_REDUCTION: 0.0,
		# 批 13-A：四个新属性（**这三份 base 字典都要有** ✗ —— 少一份，StatBlock 就会报「没有键 14」✓）
		StatBlock.StatType.CRIT_CHANCE: 0.0,
		StatBlock.StatType.CRIT_DAMAGE: 0.0,
		StatBlock.StatType.LIFESTEAL: 0.0,
		StatBlock.StatType.DODGE: 0.0,
		# 批 34：三个新属性（**三份 base 字典都要有** ✗ 少一份就崩 ✓）
		StatBlock.StatType.EXP_GAIN: 0.0,
		StatBlock.StatType.PHYSICAL_PEN: 0.0,
		StatBlock.StatType.MAGIC_PEN: 0.0,
		StatBlock.StatType.TRAINING_SPEED: 0.0,   # 批 34-I
		StatBlock.StatType.TALENT_CAP: 0.0,       # 批 34-M
		StatBlock.StatType.LUCK: 0.0,             # 批 34-M
		StatBlock.StatType.FINAL_DAMAGE: 0.0,     # 批 34-O
		StatBlock.StatType.DAMAGE_REDUCTION: 0.0, # 批 34-O
		StatBlock.StatType.FIXED_PEN: 0.0,        # 批 34-O
		StatBlock.StatType.ENEMY_COUNT: 0.0,      # 批 6.18
		StatBlock.StatType.ENEMY_STRENGTH: 0.0,
		StatBlock.StatType.KILL_GOLD: 0.0,        # 批 6.20（击杀金币 ✓）
	}

# unit_context：**纯数据快照**。unit_type 用**真实类型**（小兵型怪 = SOLDIER，Boss 也是 SOLDIER）——
# 阵营由 UnitData.faction 表达，UnitType 里永远没有 ENEMY（见 enemy_data.gd 文件头）。
# owner / source 都传 -1（怪物不属于任何玩家）；alive_time 只进快照备用（见 StatBlock.CTX_ALIVE_TIME）。
func make_context(base: Dictionary) -> Dictionary:
	return StatBlock.make_context(base, StatBlock.NO_PRIMARY_ATTR, enemy_data.unit_type,
		enemy_data.id, -1, -1, alive_time)

# ⚠️ 与 Hero.hp_ratio 同口径：**血上限还没算出来时返回 1.0**（「还没算出血量」不是「濒死」）。
func hp_ratio() -> float:
	return 1.0 if max_hp <= 0.0 else clampf(current_hp / max_hp, 0.0, 1.0)

# 生成时从词缀池随机抽 N 条（N = random_affix_count，**默认 0 = 不抽**）。
# 洗牌取前 N，与 CardPool.draw_five 同款。⚠️ 项目暂无种子化 RNG（联机那一刀统一解决）。
func _draw_affixes() -> Array[CardEffect]:
	var out: Array[CardEffect] = []
	if DebugSwitches.force_empty_affixes:   # 护栏开关（默认关）
		return out
	var n: int = maxi(0, enemy_data.random_affix_count)
	if n <= 0 or enemy_data.affix_pool.is_empty():
		return out
	var pool: Array[CardEffect] = enemy_data.affix_pool.duplicate()
	Rng.shuffle(pool)   # 【批 34-E】随机数唯一出口 ✓（联机时 Host 定序 ✓）
	for i in range(mini(n, pool.size())):
		out.append(pool[i])
	return out

# 「这个怪身上有哪些效果来源」的**统一视图**（与 Hero._collect_effect_sources / UnitStats.collect_sources 同构）：
# 返回 [{uid, effects}]，顺序 = 应用顺序（出厂被动 → 词缀 → 运行时容器）。
# ⚠️ **不能展平成一个 Array[CardEffect]**：uid 决定百分比桶「同 uid 相加、不同 uid 相乘」。
func _collect_effect_sources() -> Array:
	var out: Array = []
	out.append({"uid": enemy_data.id + ".passive", "effects": enemy_data.passive_effects})
	for i in range(_affix_effects.size()):
		out.append({"uid": "%s.affix.%d" % [enemy_data.id, i], "effects": [_affix_effects[i]]})
	for uid in active_effects.keys():
		out.append({"uid": String(uid), "effects": active_effects[uid]})
	return out

# 唯一的属性入口：白板 → 出厂被动 → 词缀 → 运行时容器 → 最终值。
# 调用时机：_ready 一次；条件效果**新触发**时一次（事件驱动，不每帧重算）。
func recalculate_stats() -> void:
	if enemy_data == null:
		return
	stats.clear_modifiers()
	var base := base_stats()
	var ctx := make_context(base)
	for src in _collect_effect_sources():
		StatBlock.apply_all(stats, src["effects"], src["uid"], ctx)
	stats.recalculate(base, StatBlock.NO_PRIMARY_ATTR)
	_refresh_combat_copies()

# 战斗层读数从 StatBlock 的**最终值**刷新。
# ⚠️ stop_distance 与 _attack_interval 必须在这里一起刷 —— 条件效果改了射程 / 攻速时行为要跟着变
#   （漏了就会出现「数值变了但行为没变」，自检很难发现）。
func _refresh_combat_copies() -> void:
	max_hp = stats.get_final(StatBlock.StatType.MAX_HP)
	attack_power = stats.get_final(StatBlock.StatType.ATTACK)
	defense = stats.get_final(StatBlock.StatType.DEFENSE)
	move_speed = stats.get_final(StatBlock.StatType.MOVE_SPEED)
	attack_range = stats.get_final(StatBlock.StatType.ATTACK_RANGE)
	# 【站位/停距】白板给了就用白板的 ✓（0 = 沿用旧行为 ✓ 逐字不变）；没给才退回 max(到位距离, 射程) ✓
	var sd: float = 0.0 if enemy_data == null else enemy_data.standing_distance
	stop_distance = maxf(arrive_radius, sd if sd > 0.0 else attack_range)
	_attack_interval = Combat.attack_interval(stats.get_final(StatBlock.StatType.ATTACK_SPEED))
	if current_hp > 0.0:
		current_hp = minf(current_hp, max_hp)   # 血上限变小就夹回（「只夹不回」：不补血）

# ---------- 条件效果（第十二刀）：单位自身条件 = 一次性、永久 ----------
#
# 判定逻辑全在 ConditionalEffect / EffectCondition 的静态函数里（**唯一实现**），
# 这里只做三件事：「取当前值 → 写容器 → 重算」。Hero 那条路径写法完全相同 ——
# 这就是「一套容器、多个写入方」：新增的只是**条件**这个写入方，容器与重算路径没为它改过。
# 【批 14-B 迁移】判定与写容器全交给 **ConditionRunner**（五类单位共用 ✓）
#   本函数只剩「把触发面转成 runner 的两个入口」✓ 判定不在这里写第二份 ✗
func _check_conditions(trigger: int, prev_value: float) -> void:
	if _cond_runner == null:
		return
	if trigger == EffectCondition.TriggerType.TIME_AFTER:
		_cond_runner.tick(0.0)          # 只评估 ✓ 存活秒数以宿主为准 ✓
	else:
		_cond_runner.notify_hp(prev_value)
	return
func _legacy_check_conditions_removed(trigger: int, prev_value: float) -> void:
	if DebugSwitches.disable_condition_triggers:
		return
	if enemy_data.conditional_effects.is_empty():
		return
	var now_value := EffectCondition.current_value(trigger, hp_ratio(), alive_time)
	var hits := ConditionalEffect.newly_triggered(enemy_data.conditional_effects, active_effects,
		trigger, prev_value, now_value)
	if hits.is_empty():
		return
	ConditionalEffect.write_into(active_effects, hits)
	recalculate_stats()    # 新效果进池 → 立刻生效
	_play_phase_pulse()    # 【阶段过渡】只表现 ✓（下一行注释说明为什么绝不碰 body）
	_broadcast_boss_hp()    # 条件可能改了血上限 → 血条跟一次
	print("[Enemy] %s 触发条件效果 %d 条 → 容器 %s" % [name, hits.size(), active_effects.keys()])

# 【阶段过渡 · 表现层】（第十二刀留的尾巴 ✓）条件（阶段 / 狂暴 / 限时）触发时给一下视觉脉冲 ✓
#   ⚠️ **只动视觉子节点** ✗：不动 body 的 `position` / `scale` ✓（那会改碰撞与判定 ✓），
#      也不动任何数值 ✓ —— 与「变身过渡只改 modulate ✓ 绝不动 scale」是同一条纪律 ✓
func _play_phase_pulse() -> void:
	var vis: Node2D = null
	for c in get_children():
		if c is Sprite2D:
			vis = c
			break
	if vis == null:
		return
	var base_scale := vis.scale
	vis.modulate = Color(1.7, 1.15, 0.6)
	var tw: Tween = vis.create_tween()
	tw.tween_property(vis, "scale", base_scale * 1.28, 0.12)
	tw.tween_property(vis, "scale", base_scale, 0.26)
	tw.parallel().tween_property(vis, "modulate", Color.WHITE, 0.38)
	print("[Enemy] ", name, " 阶段过渡（只表现 ✓ 不动 body / 不改数值 ✓）")

# ---------- 移动 + 攻击 ----------# ---------- 移动 + 攻击 ----------# ---------- 移动 + 攻击 ----------

func _physics_process(delta: float) -> void:
	if _dead or enemy_data == null:
		return

	# 光环（第十三刀）：持有者每帧调一次，内部按 0.25 秒限流
	if _aura_emitter != null:
		_aura_emitter.tick(delta)
	_unit_skills.tick(delta, enemy_data)   # 冷却递减 + 持续效果到期 + 自动施放（U2-改：统一实现）

	# 战斗机制（第十二刀）：存活秒数 + TIME_AFTER 条件（每秒检查一次）。
	# 放在行军与攻击决策之前 —— 条件效果可能当场改数值（甚至触发下一档），先结算再决策。
	alive_time += delta
	# 【批 14-B】条件 tick（推进 SECONDS 类复位 ✓）+ 血量变化轮询（掉血与**回血**都走这条 ✓）
	if _cond_runner != null:
		_cond_runner.tick(delta)
		var _hr: float = 1.0 if max_hp <= 0.0 else clampf(current_hp / max_hp, 0.0, 1.0)
		if not is_equal_approx(_hr, _cond_last_ratio):
			_cond_runner.notify_hp(_cond_last_ratio)
			_cond_last_ratio = _hr
	if _has_conditions:
		_cond_tick += delta
		if _cond_tick >= COND_CHECK_INTERVAL:
			_cond_tick = 0.0
			# prev 用「上次检查时的存活秒数」——检查每秒一次，窗口要覆盖整秒；
			# 不能传 alive_time - delta（那样窗口只有一帧，永远跨不过 1 秒以上的阈值）
			_check_conditions(EffectCondition.TriggerType.TIME_AFTER, _last_cond_time)
			_last_cond_time = alive_time

	_attack_cd -= delta

	# 每帧重新决策：路上撞见谁就打谁；没有就继续朝目的地行军。
	var target := pick_target()
	var goal_pos := Vector2.ZERO
	var attack_node: Node2D = null
	if target != null:
		goal_pos = target.global_position
		attack_node = target
	else:
		var mg := _march_goal()
		if mg.is_empty():
			# 既没有撞见敌人，也没有行军目的地：停下。
			velocity = Vector2.ZERO
			return
		goal_pos = mg["pos"]
		attack_node = mg["node"]      # 走到途中的路径点时它是 null（只是路过）

	# 【到达判定分两种】要打的目标 → 停在 stop_distance（= max(到位半径, attack_range)），
	# 不贴脸；**只是路过的途经点 → 走到就算到**（arrive_radius * 2）。
	# 早先两者共用 stop_distance，结果途经点在 attack_range=200 的怪身上永远"到不了"：
	# 它在离点 200 处就停住，不会推进到下一个点（R13 抓出来的）。
	var arrive_dist := stop_distance
	if attack_node == null:
		arrive_dist = arrive_radius * 2.0
	var to_goal := goal_pos - global_position
	if to_goal.length() > arrive_dist:
		# 不做寻路：直接朝当前目标走直线。
		# mask 含层 1（地形），路上有墙会被挡住 / 沿墙滑 —— 不处理绕行。
		velocity = to_goal.normalized() * move_speed
		move_and_slide()
		return

	# 进入攻击距离 → **停下再打**，不追、不贴脸、不穿过目标
	velocity = Vector2.ZERO
	if attack_node != null:
		_try_attack(attack_node)

func _try_attack(target) -> void:
	if _attack_cd > 0.0 or not is_instance_valid(target):
		return
	if not target.has_method("take_damage"):
		return
	_attack_cd = _attack_interval
	var dv = target.get("defense")
	var target_defense: float = 0.0 if dv == null else float(dv)
	# 【伤害结算层】统一入口 ✓（怪也能吃到「对友方伤害 +10%」这类修正 ✓ 双方对称 ✓）
	DamagePipeline.strike(self, target, attack_power, target_defense, false)
	_show_attack(target)

# 攻击可视化：攻击线 + 目标闪一下。两者都是「只负责画」，不含任何战斗逻辑。
func _show_attack(target) -> void:
	if attack_line != null and target is Node2D:
		attack_line.flash_to((target as Node2D).global_position)
	Combat.flash_hit(target)
