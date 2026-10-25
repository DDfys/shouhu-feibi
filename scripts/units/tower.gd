# scripts/units/tower.gd
# 防御塔：不移动的炮台。**与基地最大的区别是属性接 StatBlock** ——
#   基地是「_ready 抄一次白板就固定」，塔是「**无 HeroProgress 的属性消费者**」（见 UnitStats）：
#   抽卡 / 移除卡之后已有塔会自动重算，这是 RTS 流的核心玩法。
#
# 【与基地对称】同样 CharacterBody2D + MOTION_MODE_FLOATING + 不移动；攻击走 StaticAttacker（共用）。
# 【组】building + selectable，**不进 unit** —— 塔是建筑档，框选优先级「单位 > 建筑」（ARCHITECTURE §十四）。
# 【碰撞】层 3「友方单位」(值 4) + mask 1「地形」，与基地一致；
#   怪能撞到塔是因为 enemy.tscn 的 mask 里含层 3（第九刀改的，塔才真的挡路）。
# 【死亡】塔没有灵魂（没有 HeroProgress）—— 血空就原地消失，不掉钱、不发 enemy_died。
class_name Tower
extends CharacterBody2D

const GROUP_BUILDINGS := "building"
# 占位贴图边长：比单位(48)大、比基地(96)小
const DEBUG_SPRITE_SIZE := 64.0

@export var tower_data: TowerData

# 光环发射器（第十五刀 A3）：塔也能当**光环持有者**（增益塔）—— 接线与英雄一模一样的 3 行。
var _aura_emitter: AuraEmitter = null

# 技能（第十五刀 U2-改）：与 UnitStats 同构的通用能力 —— 塔也能有技能 ✓
var _unit_skills := UnitSkills.new()
@export var owner_peer_id: int = 0        # 谁造的 —— 决定吃谁的天赋格（也是 SELF 作用域的来源）
@export var pick_radius: float = 40.0     # 点选命中半径（selectable）

# 属性面板靠 stats 字段认单位（hero_stats_panel：u.get("stats") != null）——塔因此自动可展示。
var stats: StatBlock = StatBlock.new()
var max_hp: float = 0.0
var current_hp: float = 0.0
var attack_power: float = 0.0
var defense: float = 0.0
var attack_range: float = 0.0
var hp_regen_percent: float = 0.0
var icon: Texture2D = null

# 攻击类型 / 护甲类型：与基地一致，**先存字段，本刀不用它算伤害**。
var attack_type: StringName = &"normal"
var armor_type: StringName = &"fortified"

var _unit_stats: UnitStats = null
var _cond_runner: ConditionRunner = null   # 批 12-B：条件效果（共用行为对象）
var _cond_last_ratio: float = 1.0          # 上一次血量比例（掉血/回血都靠它发现变化）
var _attacker: StaticAttacker = null
var _dead: bool = false
# ---------- 运行时效果容器（第十二刀）----------
# key = 来源 uid，value = Array[CardEffect]。**放节点、不放 .tres**：它是「当前被施加了什么」，
# 不是设计时定义（ARCHITECTURE §十七：来源各异、应用统一；本刀无写入方，容器先立起来）。
var active_effects: Dictionary = {}
# 存活秒数：**节点自记、累加 delta**，不用墙钟（暂停 / 时间缩放 / headless 快跑下都跟游戏时间一致）。
# 给 TIME_AFTER 类条件效果用；也进 unit_context 快照（CTX_ALIVE_TIME）。
var alive_time: float = 0.0

@onready var attack_line: Node2D = get_node_or_null("AttackLine")

func _ready() -> void:
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	add_to_group(GROUP_BUILDINGS)   # 怪的建筑目标候选（aggro 半径内会顺手打）
	add_to_group("selectable")      # 可点选（建筑档）；**不进 unit** —— 塔不能被框选（见文件头）
	add_to_group("units_all")       # 吃属性层的单位（第十三刀：光环 / 技能按这个组查范围）

	if tower_data == null:
		push_warning("[Tower] tower_data 为空：血量 0，等于一座废塔")
		return

	icon = tower_data.icon
	hp_regen_percent = tower_data.hp_regen_percent
	_ensure_visual()

	# 先建攻击器，再算属性 —— 这样 _refresh_combat_copies() 能一次性把数值刷进去
	_attacker = StaticAttacker.new(self, attack_line)
	_unit_stats = UnitStats.new()
	_unit_stats.setup(tower_data, owner_peer_id)
	stats = _unit_stats.stats
	recalculate_stats()
	current_hp = max_hp
	# 【批 12-B】条件效果就位：与 halo/技能同一条线（单位是容器 ✓ 条件对谁都一样 ✓）
	_cond_runner = ConditionRunner.new()
	_cond_runner.setup(self)
	_cond_last_ratio = 1.0
	_setup_auras()      # 光环（A3）：白板上有 auras 才建发射器
	_unit_skills.setup(self, tower_data)   # 技能（U2-改）：白板有 skills 就有 ✓ 天生会（塔没有技能点）

	# 抽卡 / 移除卡 / 进化 → 已有塔一起更新（RTS 流的核心玩法）。
	# 【单机 vs 多玩家】talent_slot_updated 不带 peer_id：单机只算一次；多玩家时**其他玩家抽卡
	#   也会把这座塔白算一次** —— 但读的是它自己 owner 的天赋格，所以**结果正确**，
	#   只是多花一次无谓的计算（多玩家那一刀再按 peer_id 收窄信号）。
	EventBus.talent_slot_updated.connect(_on_talent_slot_updated)

	print("[Tower] %s hp=%.1f/%.1f 攻=%.1f 防=%.1f 射程=%.1f 攻速间隔=%.3f 归属=%d"
		% [name, current_hp, max_hp, attack_power, defense, attack_range, _attacker.attack_interval, owner_peer_id])

func _exit_tree() -> void:
	_clear_auras()      # 身体没了 → 写出去的 aura:* 必须撤回（否则目标永久吃加成）
	_unit_skills.clear_all()
	if EventBus.talent_slot_updated.is_connected(_on_talent_slot_updated):
		EventBus.talent_slot_updated.disconnect(_on_talent_slot_updated)

# ---------- 光环（第十五刀 A3）----------

# 从白板读光环清单建发射器；没有光环就什么都不建（普通塔零开销）。
func _setup_auras() -> void:
	if tower_data == null or tower_data.auras.is_empty():
		return
	_aura_emitter = AuraEmitter.new()
	_aura_emitter.setup(self, tower_data.auras)

func _clear_auras() -> void:
	if _aura_emitter != null:
		_aura_emitter.clear_all()

# ---------- 属性 ----------

# 唯一的属性入口。塔不重算什么「等级 / 台账」——那三段输入只有英雄有（见 UnitStats 顶部注释）。
# ---------- 升级 / 拆除（第十六刀批 3）----------

# 能不能升：白板有 `upgrade_to` 且没死 ✓（价格另判 ✓）
func can_upgrade() -> bool:
	return tower_data != null and tower_data.upgrade_to != null and not _dead

func upgrade_cost() -> int:
	return 0 if tower_data == null else tower_data.upgrade_cost

# 升级 = **换白板 + 重算** ✓（复用 UnitStats.setup ✓ 不另开等级系统 ✗）
#   扣钱走 `GameManager.spend_gold`（钱的唯一入口 ✓）；钱不够**什么都不做** ✓
func upgrade() -> bool:
	if not can_upgrade():
		return false
	var cost := upgrade_cost()
	if cost > 0 and not GameManager.spend_gold(cost):
		return false
	var old_data := tower_data
	tower_data = old_data.upgrade_to
	icon = tower_data.icon
	hp_regen_percent = tower_data.hp_regen_percent
	if _unit_stats != null:
		_unit_stats.setup(tower_data, owner_peer_id)      # setup 是幂等的 ✓ 直接换白板 ✓
	recalculate_stats()
	_clear_auras()
	_setup_auras()
	_unit_skills.setup(self, tower_data)                  # 升级换技能表 ✓
	_ensure_visual()
	EventBus.tower_upgraded.emit(tower_data, cost, global_position)
	print("[Tower] 升级为 ", tower_data.id, " 花了 ", cost)
	return true

# 拆除退款（几成写在白板上 ✓）
func sell_refund() -> int:
	if tower_data == null:
		return 0
	return int(round(float(tower_data.build_cost) * tower_data.sell_ratio))

# 拆除：退款 → 发信号 → 自己离场 ✓（钱的唯一入口仍是 GameManager ✓）
func sell() -> bool:
	if _dead or tower_data == null:
		return false
	var refund := sell_refund()
	if refund > 0:
		GameManager.add_gold(refund)
	EventBus.tower_sold.emit(tower_data, refund, global_position)
	print("[Tower] 拆除 ", tower_data.id, " 退款 ", refund)
	remove_from_group("selectable")
	remove_from_group("building")
	queue_free()
	return true

func recalculate_stats() -> void:
	if _unit_stats == null:
		return
	_unit_stats.recalculate(active_effects, alive_time)
	_refresh_combat_copies()
	# 血上限可能因为卡的变动而变小 → 把当前血夹回来。
	# 【不回血】加血上限不补当前血（与 hero.gd 同口径：只夹不回）。
	#   老项目是 hp += (新max - 旧max)（抽卡当场回血），本项目英雄没这么做，塔沿用英雄口径保持两处一致。
	if current_hp > 0.0:
		current_hp = minf(current_hp, max_hp)

# 战斗层读数从 StatBlock 的**最终值**刷新（重算时刷一次，不是每帧查）。
func _refresh_combat_copies() -> void:
	max_hp = stats.get_final(StatBlock.StatType.MAX_HP)
	attack_power = stats.get_final(StatBlock.StatType.ATTACK)
	defense = stats.get_final(StatBlock.StatType.DEFENSE)
	attack_range = stats.get_final(StatBlock.StatType.ATTACK_RANGE)
	if _attacker != null:
		_attacker.attack_power = attack_power
		_attacker.attack_range = attack_range
		# 攻速走 Combat（它读的是 StatBlock 最终攻速，不是白板原始值）
		_attacker.attack_interval = Combat.attack_interval(stats.get_final(StatBlock.StatType.ATTACK_SPEED))

func _on_talent_slot_updated(_cards: Array) -> void:
	recalculate_stats()

# 统一视图（第十二刀）：这个单位身上有哪些效果来源 —— 与重算**共用同一份实现**
# （UnitStats.collect_sources），不在节点里再写一遍收集逻辑。
func _collect_effect_sources() -> Array:
	if _unit_stats == null:
		return []
	return _unit_stats.collect_sources(active_effects)

# 表现：优先 TowerData.model_scene，否则用 icon 占位（不缩放的话一张 1536 的图会铺满视野）。
func _ensure_visual() -> void:
	if tower_data == null:
		return
	if tower_data.model_scene != null:
		add_child(tower_data.model_scene.instantiate())
	elif icon != null:
		var spr := Sprite2D.new()
		spr.name = "DebugIconPlaceholder"
		spr.texture = icon
		var w := float(icon.get_width())
		if w > 0.0:
			spr.scale = Vector2.ONE * (DEBUG_SPRITE_SIZE / w)
		add_child(spr)

# ---------- 战斗 ----------

# 不移动的炮台：回复（箭塔白板是 0）+ 索敌攻击，两件事都交给共享实现。
func _physics_process(delta: float) -> void:
	if _dead or tower_data == null:
		return
	alive_time += delta      # 存活秒数（第十二刀）：只在活着时累加
	# 【批 12-B】条件效果：**与属性/技能/光环同一条线**，五类单位都一样 ✓（塔/兵/基地以前根本没有检查点 ✗）
	if _cond_runner != null:
		_cond_runner.tick(delta)
		# 掉血与**回血**都走这里 ✓（TOGGLE 的「血回到 50% 以上要消失」全靠它 ✓）——用比对而非挂钩，避免改动 5 条伤害路径 ✓
		var _hr: float = 1.0 if max_hp <= 0.0 else clampf(current_hp / max_hp, 0.0, 1.0)
		if not is_equal_approx(_hr, _cond_last_ratio):
			_cond_runner.notify_hp(_cond_last_ratio)
			_cond_last_ratio = _hr
	if _aura_emitter != null:
		_aura_emitter.tick(delta)   # 光环：0.25 秒限流在内部（A3）
	_unit_skills.tick(delta, tower_data)   # 技能：冷却 + 自动施放（U2-改）
	if hp_regen_percent > 0.0 and current_hp < max_hp:
		current_hp = minf(max_hp, current_hp + max_hp * hp_regen_percent * 0.01 * delta)
	if _attacker != null:
		_attacker.tick(delta)

# 塔是**静止目标**：不做「谁在打我」的统计，挨打就掉血。
# 【伤害结算层】`source` = 伤害来源（反伤要用它打回去 ✓ 不填也不报错 ✓ 兼容旧调用 ✓）
func take_damage(amount: float, source = null, is_crit: bool = false) -> void:
	if _dead:
		return
	current_hp -= amount
	_spawn_damage_number(amount, is_crit)
	if current_hp <= 0.0:
		die()

# 【治疗】与 `take_damage` **对称**的一条路 ✓（牧师用 ✓ 第十六刀批 2）
#   ⚠️ 不能靠「负伤害」实现 ✗：那样会走死亡判定、还会显示负数 ✓ 治疗必须**夹血上限** ✓

# 【暴击飘字】（第十六刀收尾批 ✓ 批 1 留的边界）暴击用**金色更大的数字** ✓ 非暴击沿用原样 ✓
#   ⚠️ 表现层 ✓：只决定飘字长什么样 ✗ **不参与任何结算** ✓（数值早在 `DamagePipeline` 里算完了 ✓）

func _spawn_damage_number(amount: float, is_crit: bool) -> void:
	if is_crit:
		# 暴击 = 橙红 + 更大 ✓（默认色本身是金色 ✓ 所以暴击得**换色**才区分得开 ✓）
		DamageNumber.spawn(get_parent(), global_position + Vector2(0, -18), amount, Color(1.0, 0.42, 0.15), 1.35)
	else:
		DamageNumber.spawn(get_parent(), global_position + Vector2(0, -18), amount)

func heal(amount: float, source = null) -> void:
	if _dead:
		return
	if amount <= 0.0:
		return
	var mx: float = stats.get_final(StatBlock.StatType.MAX_HP)
	current_hp = minf(current_hp + amount, mx)
	DamageNumber.spawn(get_parent(), global_position + Vector2(0, -18), amount, Color(0.55, 1.0, 0.62))  # 绿字 ✓
func is_dead() -> bool:
	return _dead

# 【统一访问器】命令卡/面板只问「你有没有技能书」，不问「你是什么类型」✓
# 【统一访问器（第十五刀 U2-改）】命令卡 / 面板只问能力，**不问「你是什么类型」**：
#   · `unit_data()`   —— 它的白板（技能 / 光环 / 能造什么，全在这一份数据里）
#   · `unit_owner_id()` —— 谁的单位（决定命令卡能不能点：不是你的单位照样显示，只是置灰 ✓ war3 同款）
func unit_data() -> UnitData:
	return tower_data

func unit_owner_id() -> int:
	return owner_peer_id
# 条件效果的行为对象（批 12-B）：攻击前钩子与自检都要用它 ✓
func condition_runner() -> ConditionRunner:
	return _cond_runner

func skill_book() -> SkillBook:
	return _unit_skills.book

# 血空：原地消失。塔没有灵魂（没有 HeroProgress）——死了就是没了，不复活、不掉钱、不发 enemy_died。
func die() -> void:
	if _dead:
		return
	_dead = true
	# 【批 4.5】死亡**记录** ✓ —— 回合结束会**原地重建** ✓（用户：被摧毁的建筑回合结束复原 ✓）
	GameManager.record_dead_unit("tower", tower_data, global_position, owner_peer_id, get_parent())
	# 【批 6.14】塔死了 → 网格里那块洞要**补回来** ✓ 否则单位会绕着一个不存在的塔走 ✗
	preload("res://scripts/map/nav_boot.gd").rebake()
	current_hp = 0.0
	_clear_auras()      # 死亡立刻撤光环（A3）
	_unit_skills.clear_all()   # 技能同理（U2-改）
	if _cond_runner != null:
		_cond_runner.clear_all()   # 条件效果的层/门条目同理（批 12-B）
	queue_free()
