# scripts/units/base.gd
# 基地实体。和 hero.gd / enemy.gd 对称：CharacterBody2D，数值从 UnitData 白板抄一次。
#
# 【为什么用 UnitData 而不是 BaseData】判断标准是「基地需要**新数据字段**时才建 BaseData」。
#   本刀基地要的 max_hp / attack / defense / attack_speed / attack_range 全在 UnitData 里，
#   唯一缺的 hp_regen_percent 也已经加成 UnitData 的**通用**字段（英雄将来也用得上）。
#   基地的**专属性是行为不是数据**（不移动、被打就判负、将来可升级/武器化），行为写在代码里。
#   等真出现基地独有的数据字段（如「可建造槽位」「武器化形态」）再拆 BaseData，别提前建。
#
# 【不移动】没有移动逻辑，velocity 永远 ZERO。
# 【生产（第十一刀）】基地是**第一个生产者**：队列里的兵按 build_time 一只一只出厂，
#   出厂后自动走向集结点（若玩家设过）。判定（能不能造 / 队列满没满 / 钱够不够）全在
#   try_enqueue_soldier() 里，**UI 只负责调它**（ARCHITECTURE 第三章：UI 不碰核心逻辑）。
# 【集结点（第十一刀）】rally_point 是「生产建筑通用」的概念，现在只有基地这一个消费者；
#   真出现兵营时，把 rally_point + _spawn_soldier 一起抽成组件（参照 StaticAttacker 的抽取时机）。
# 【反击】攻击范围内最近的敌人，间隔走 Combat.attack_interval，伤害走 Combat.damage。
#   ⚠️ 第九刀起这段**不再写在这里** —— 与塔共用的 StaticAttacker（索敌 / 冷却 / 伤害 / 攻击线 + 闪白）。
#     基地只负责"我有哪些数值"，不重复实现"怎么打"；塔也用它，不复制粘贴。
class_name Base
extends CharacterBody2D

const GROUP_BUILDINGS := "building"

# 占位贴图的显示边长。基地要比单位大一点才看得出是建筑（hero/enemy 是 48）。
const DEBUG_SPRITE_SIZE := 96.0

# 兵出厂的场景（与 SpawnGate.ENEMY_SCENE / BuildSite.TOWER_SCENE 同款：场景路径是常量的唯一出处）
const SOLDIER_SCENE := "res://scenes/units/soldier.tscn"
# 生产队列上限。满了拒绝入队（**不扣钱、不入队**，判定在 try_enqueue_soldier 里）。
const MAX_QUEUE := 10
# 出兵点在基地外的外扩距离：够远，不与基地自己的碰撞体重叠。
const SPAWN_RING := 30.0

# 集结点旗子配色（只负责画）
const RALLY_COLOR := Color(0.45, 0.85, 1.0, 0.95)
const RALLY_FILL := Color(0.45, 0.85, 1.0, 0.22)

@export var base_data: UnitData
@export var peer_id: int = 0                 # 属于哪个玩家（单机 = 0）
@export var pick_radius: float = 60.0        # 点选命中半径（selectable）

var max_hp: float = 0.0
var current_hp: float = 0.0
# 【批 1 · 2026-10-24 新战斗流程】**无敌出兵点** ✓（用户定义 ✓）
#   true = 没有血条 ✓ 没有攻击 ✗ 不会被打 ✓ 不吸引仇恨 ✗ 不参与回合失败 ✓ **只用于出兵** ✓
#   false = 旧版本（有血条 / 会死 / 游侠模式 ✓）—— **保留** ✓ 万一后续开发其他模式可以用 ✓
var invincible: bool = true
var attack_power: float = 0.0
var defense: float = 0.0
var attack_range: float = 0.0
var attack_speed: float = 0.0
var hp_regen_percent: float = 0.0
var icon: Texture2D = null

# 攻击类型 / 护甲类型：**先存字段，本刀不用它算伤害**（伤害仍是 Combat.damage 的纯差值）。
# 等做「攻击类型 × 护甲类型」那张表时再消费。
var attack_type: StringName = &"normal"
var armor_type: StringName = &"fortified"

# 攻击行为（索敌 / 冷却 / 伤害 / 攻击线 + 闪白）与塔共用，见 StaticAttacker。
var _attacker: StaticAttacker = null
var _dead: bool = false
var _last_hp_sent: int = -1

# ---------- 生产队列（第十一刀）----------
# 队列里只放「要生产哪种兵」的白板；生产进度用一根倒计时表示（同时只生产一只）。
# ---------- 属性层（第十五刀批次 C）----------
var active_effects: Dictionary = {}      # 运行时容器（光环 / 条件 / 技能写进来的）
var stats: StatBlock = null              # 最终值从这里读（EffectWriter / 光环都按这个约定找容器与 stats）
var _unit_stats: UnitStats = null
var _cond_runner: ConditionRunner = null   # 批 12-B：条件效果（共用行为对象）
var _cond_last_ratio: float = 1.0          # 上一次血量比例（掉血/回血都靠它发现变化）
var alive_time := 0.0                    # 存活秒数（TIME_AFTER 类条件要用）

# 技能（第十五刀 U2-改）：与 UnitStats 同构的通用能力 —— 基地也能有技能 ✓
var _unit_skills := UnitSkills.new()

# ---------- 生产队列（第十一刀）----------
var production_queue: Array[SoldierData] = []
# 队首那只兵**剩余**的生产秒数。<= 0 表示当前没在生产（队列空 / 还没开工）。
var production_left: float = 0.0

# ---------- 集结点（第十一刀）----------
var rally_point: Vector2 = Vector2.ZERO
var has_rally_point: bool = false

@onready var attack_line: Node2D = get_node_or_null("AttackLine")

func _ready() -> void:
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	add_to_group(GROUP_BUILDINGS)   # 怪在没有英雄时会找它
	add_to_group("selectable")      # 可点选（建筑档）

	if base_data == null:
		push_warning("[Base] base_data 为空：血量 0，开局即毁")
		return

	# 【第十五刀批次 C：基地也接属性层】以前是「_ready 抄一次白板、之后固定」✗ →
	#   结果是 `TargetType.BASE` 的卡、光环、技能对基地**一律无效**（枚举挂着却是死的）✗。
	#   现在与塔/兵走同一条路（`UnitStats`：白板 + 出厂被动 + 天赋卡 + 运行时容器）✓
	#   注意它**也读 owner 的天赋格** —— 所以 `BASE` 卡从这一刀起真的生效 ✓
	_unit_stats = UnitStats.new()
	_unit_stats.setup(base_data, peer_id)
	stats = _unit_stats.stats
	hp_regen_percent = base_data.hp_regen_percent
	icon = base_data.icon
	add_to_group("units_all")   # 基地现在是属性层消费者 → 光环 / 技能也能作用到它
	_attacker = StaticAttacker.new(self, attack_line)
	recalculate_stats()            # 算完直接把数值刷进攻击器（与塔同一口径）
	current_hp = max_hp
	# 【批 12-B】条件效果就位：与 halo/技能同一条线（单位是容器 ✓ 条件对谁都一样 ✓）
	_cond_runner = ConditionRunner.new()
	_cond_runner.setup(self)
	_cond_last_ratio = 1.0
	EventBus.talent_slot_updated.connect(_on_talent_slot_updated)
	_unit_skills.setup(self, base_data)   # 技能（U2-改）：白板有 skills 就有 ✓

	# 同步到 PlayerData + 广播（HUD 血条靠它）
	var p := GameManager.get_local_player()
	if p != null:
		p.base_max_hp = max_hp
		p.base_hp = current_hp
		p.base_alive = true

	_ensure_visual()
	_broadcast_hp()
	print("[Base] %s hp=%.1f/%.1f atk=%.1f 射程=%.1f 回复=%.1f%%/s 攻击间隔=%.3f"
		% [name, current_hp, max_hp, attack_power, attack_range, hp_regen_percent, _attacker.attack_interval])

# 表现：优先 model_scene，否则用 icon 占位（基地没有贴图就是隐形的 —— 和英雄同一个坑）。
# DEBUG_SPRITE_SIZE 比单位大（96 vs 48），让建筑一眼能认出来。
# 唯一的属性入口（与塔/兵同构）：白板 + 出厂被动 + 天赋卡 + 运行时容器 → StatBlock.recalculate。
# 每次抽卡/移除/进化、以及条件效果触发后都会调用 ✓
func recalculate_stats() -> void:
	if _unit_stats == null or base_data == null:
		return
	_unit_stats.recalculate(active_effects, alive_time)
	max_hp = stats.get_final(StatBlock.StatType.MAX_HP)
	attack_power = stats.get_final(StatBlock.StatType.ATTACK)
	defense = stats.get_final(StatBlock.StatType.DEFENSE)
	attack_range = stats.get_final(StatBlock.StatType.ATTACK_RANGE)
	attack_speed = stats.get_final(StatBlock.StatType.ATTACK_SPEED)
	current_hp = minf(current_hp, max_hp)        # 只夹不回：血上限变了不会凭空回血 ✓
	if _attacker != null:
		_attacker.attack_power = attack_power
		_attacker.attack_range = attack_range
		_attacker.attack_interval = Combat.attack_interval(attack_speed)
	_broadcast_hp()                              # HUD 血条跟着刷

func _on_talent_slot_updated(_cards: Array) -> void:
	recalculate_stats()

func _exit_tree() -> void:
	_unit_skills.clear_all()   # 技能（U2-改）
	if EventBus.talent_slot_updated.is_connected(_on_talent_slot_updated):
		EventBus.talent_slot_updated.disconnect(_on_talent_slot_updated)

# 【统一访问器】命令卡只问「有没有技能书」✓
# 【统一访问器（第十五刀 U2-改）】命令卡 / 面板只问能力，**不问「你是什么类型」**：
#   · `unit_data()`   —— 它的白板（技能 / 光环 / 能造什么，全在这一份数据里）
#   · `unit_owner_id()` —— 谁的单位（决定命令卡能不能点：不是你的单位照样显示，只是置灰 ✓ war3 同款）
func unit_data() -> UnitData:
	return base_data

func unit_owner_id() -> int:
	return peer_id
# 条件效果的行为对象（批 12-B）：攻击前钩子与自检都要用它 ✓
func condition_runner() -> ConditionRunner:
	return _cond_runner

func skill_book() -> SkillBook:
	return _unit_skills.book

# 【统一访问器】队列容量（命令卡不引用具体类的常量 ✓）
func queue_capacity() -> int:
	return MAX_QUEUE

func _ensure_visual() -> void:
	if base_data == null:
		return
	if base_data.model_scene != null:
		add_child(base_data.model_scene.instantiate())
	elif icon != null:
		# 占位用，**不属于战斗逻辑**；必须缩放，icon 是 1536×1536
		var spr := Sprite2D.new()
		spr.name = "DebugIconPlaceholder"
		spr.texture = icon
		var w := float(icon.get_width())
		if w > 0.0:
			var s := DEBUG_SPRITE_SIZE / w
			spr.scale = Vector2(s, s)
		add_child(spr)

# ---------- 受击 / 死亡 ----------

# 【伤害结算层】`source` = 伤害来源（反伤要用它打回去 ✓ 不填也不报错 ✓ 兼容旧调用 ✓）
func take_damage(amount: float, source = null, is_crit: bool = false) -> void:
	if invincible:
		return   # 【批 1】无敌 ✓ 不会被打 ✓（连飘字都不出 ✓）
	if _dead:
		return
	current_hp -= amount
	_spawn_damage_number(amount, is_crit)
	_broadcast_hp()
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
	_broadcast_hp()
# 供怪 / 自检查询；_march_goal 与 _nearest_in_group 都会过滤掉已死的目标
func is_dead() -> bool:
	return _dead

# 血空。PlayerData 的写入交给 GameManager.on_player_base_destroyed（它负责 base_hp/base_alive/
# 游侠模式 + 广播 player_base_destroyed）；判负**不在这里**。
#
# 【第八刀】临时 game_over 已删除：基地被毁 = 该玩家进入**游侠模式**，游戏继续
#   （DESIGN §三.3 / §六.2：仍能抽卡、仍拿波次结算金币，只是不能建造 / 不能重建基地）。
#   判负交回英雄状态机：全员 WAITING + 10 秒最后救援窗口超时
#   （HeroStateTracker._on_rescue_window_timeout → EventBus.game_over）。
func die() -> void:
	if _dead:
		return
	_dead = true
	current_hp = 0.0
	GameManager.on_player_base_destroyed(peer_id)
	_broadcast_hp()
	if _cond_runner != null:
		_cond_runner.clear_all()   # 条件效果的层/门条目（批 12-B）
	queue_free()

# ---------- 反击（基地不移动）----------

func _physics_process(delta: float) -> void:
	if _dead or base_data == null:
		return
	alive_time += delta      # 存活秒数（属性层批次 C：TIME_AFTER 类条件要用）
	# 【批 12-B】条件效果：**与属性/技能/光环同一条线**，五类单位都一样 ✓（塔/兵/基地以前根本没有检查点 ✗）
	if _cond_runner != null:
		_cond_runner.tick(delta)
		# 掉血与**回血**都走这里 ✓（TOGGLE 的「血回到 50% 以上要消失」全靠它 ✓）——用比对而非挂钩，避免改动 5 条伤害路径 ✓
		var _hr: float = 1.0 if max_hp <= 0.0 else clampf(current_hp / max_hp, 0.0, 1.0)
		if not is_equal_approx(_hr, _cond_last_ratio):
			_cond_runner.notify_hp(_cond_last_ratio)
			_cond_last_ratio = _hr
	_unit_skills.tick(delta, base_data)   # 技能：冷却 + 自动施放（U2-改）

	# 回复：相对 max_hp 的每秒百分比
	if hp_regen_percent > 0.0 and current_hp < max_hp:
		current_hp = minf(max_hp, current_hp + max_hp * hp_regen_percent * 0.01 * delta)
		_broadcast_hp()

	# 生产队列：一只一只出厂（与索敌互不影响，各走各的）
	_tick_production(delta)

	# 索敌 + 攻击（含冷却）在 StaticAttacker 里，基地与塔共用同一份实现。
	# 【批 1】无敌出兵点**没有攻击** ✓（用户明确 ✓）
	if _attacker != null and not invincible:
		_attacker.tick(delta)

# ---------- 生产队列（第十一刀）----------

# 现在能不能生产：基地还在、且该玩家不在游侠模式（与 BuildManager.can_build_now 同一条判据）。
func can_produce() -> bool:
	if _dead or base_data == null:
		return false
	var p: PlayerData = GameManager.players.get(peer_id)
	return p != null and p.can_build()

func queue_size() -> int:
	return production_queue.size()

func is_producing() -> bool:
	return production_left > 0.0

# 队首那只的进度 0..1（没在生产返回 0）。UI 的进度条读它。
func production_progress() -> float:
	var total := _current_build_time()
	if total <= 0.0 or production_left <= 0.0:
		return 0.0
	return clampf(1.0 - production_left / total, 0.0, 1.0)

# 队首那只兵的生产时长（队空返回 0）。
func _current_build_time() -> float:
	if production_queue.is_empty():
		return 0.0
	var d: SoldierData = production_queue[0]
	return 0.0 if d == null else maxf(0.01, float(d.build_time))

# 入队的**唯一入口**（UI 只调这个方法，钱 / 上限 / 游侠模式一律不判第二遍）。
# 三重判定按「便宜的先判、失败都不能留下副作用」排序：
#   ① 能生产吗（基地在 & 非游侠）② 队列满了吗 ③ 钱够吗 —— 任一不过都**不扣钱、不入队**。
# 扣钱走 GameManager.spend_gold（钱的唯一入口），与塔用同一个。
func try_enqueue_soldier(data: SoldierData) -> bool:
	if data == null or _dead:
		return false
	if not can_produce():
		return false
	if production_queue.size() >= MAX_QUEUE:
		return false
	# 【单机 vs 多玩家】这里花的是**本地玩家**的钱（与 BuildManager 同口径）；
	#   多玩家那一刀再按 peer_id 收窄成「发起者花钱」。
	if GameManager.gold < data.build_cost:
		return false
	if not GameManager.spend_gold(data.build_cost):
		return false
	production_queue.append(data)
	EventBus.soldier_queued.emit(data)
	return true

# 每帧由 _physics_process 推。**同时只生产一只**：队首倒计时走完 → 出兵 → 下一只从 0 开始。
# 不能生产时（游侠模式）生产线停摆、**队列保留**（不悄悄清空玩家的队列）。
func _tick_production(delta: float) -> void:
	if not can_produce():
		return
	if production_queue.is_empty():
		production_left = 0.0
		return
	if production_left <= 0.0:
		production_left = _current_build_time()   # 开工：队首这只
	production_left -= delta
	if production_left <= 0.0:
		production_left = 0.0
		var data: SoldierData = production_queue.pop_front()
		_spawn_soldier(data)

# 出兵：生成到**本基地的父节点**（= World，与 BuildSite.spawn_tower 同款分工），
# 加进树之后再设 global_position（父节点不一定在原点）。
func _spawn_soldier(data: SoldierData):
	if data == null:
		return null
	var parent: Node = get_parent()
	if parent == null:
		return null
	var scene: PackedScene = load(SOLDIER_SCENE)
	if scene == null:
		return null
	var s = scene.instantiate()
	s.soldier_data = data
	s.owner_peer_id = peer_id
	parent.add_child(s)
	s.global_position = _spawn_point()
	# 新兵出厂就朝集结点走（玩家右键点地面设过点才算）
	if has_rally_point:
		s.move_to(rally_point)
	EventBus.soldier_spawned.emit(s)
	return s

# 出兵点：基地外扩一圈（用 pick_radius 而不是硬编码像素，基地变大时出兵点跟着外移）
#   ⚠️ 【批 6.13】必须**绕圈错开** ✗ —— 旧版是**固定一个点** ✗ → 连续出厂的兵生成在同一像素 ✓
#   而兵现在**会互相碰撞** ✓（用户要求 ✓）→ 出生即重叠 ✓ 且静止的物理体**不会自动弹开** ✗ → 永远叠着 ✓
#   现在按 12 个方位轮转 ✓ → 相邻两兵至少差 ~1.5 个身位 ✓
var _spawn_seq: int = 0

func _spawn_point() -> Vector2:
	var ang: float = float(_spawn_seq) * TAU / 12.0
	_spawn_seq = (_spawn_seq + 1) % 12
	return global_position + Vector2(cos(ang), sin(ang)) * (pick_radius + SPAWN_RING)

# ---------- 集结点（第十一刀）----------

# SelectionController 在「选中基地 + 右键点地面」时调。**只存点，不校验地形** ——
# 集结点是个纯的路点指令，和右键移动点同一性质（右键移动也不校验地形）。
func set_rally_point(p: Vector2) -> void:
	rally_point = p
	has_rally_point = true
	queue_redraw()

func clear_rally_point() -> void:
	has_rally_point = false
	queue_redraw()

# 集结点表现：从基地拉一条虚线到点上 + 一个旗子。**只负责画**，查询接口不变（换美术删掉即可）。
func _draw() -> void:
	if not has_rally_point:
		return
	var p := to_local(rally_point)
	draw_dashed_line(Vector2.ZERO, p, RALLY_COLOR, 2.0, 12.0)
	draw_circle(p, 9.0, RALLY_FILL)
	draw_arc(p, 9.0, 0.0, TAU, 24, RALLY_COLOR, 2.0, true)
	draw_line(p, p + Vector2(0.0, -40.0), RALLY_COLOR, 2.0, true)
	draw_colored_polygon(PackedVector2Array([
		p + Vector2(0.0, -40.0),
		p + Vector2(22.0, -30.0),
		p + Vector2(0.0, -20.0),
	]), RALLY_COLOR)

# 血量广播：只在**整数位变化**时发，避免回复期间每帧刷信号
func _broadcast_hp() -> void:
	var p := GameManager.get_local_player()
	if p != null:
		p.base_hp = current_hp
	var ihp := int(ceil(current_hp))
	if ihp == _last_hp_sent:
		return
	_last_hp_sent = ihp
	EventBus.base_hp_changed.emit(peer_id, current_hp, max_hp)
