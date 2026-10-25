# scripts/units/soldier.gd
# 兵：**会移动的属性消费者**（白板来自 SoldierData，卡走 UnitStats）。
#
# 【与塔/基地的关系】塔与基地是 StaticAttacker 的宿主（不移动的炮台）；兵同样是属性消费者，
#   但它要移动，所以「什么时候走、走到哪」这套**行为状态机**写在本文件里。
# 【与英雄的关系】移动口径与 hero.gd 一致（右键=纯移动 / 右键敌方=指定目标并接管移动 /
#   走进射程停下打 / 没有指令就原地不动），但**没有** HeroProgress —— 没有等级、经验、
#   技能点、力敏智，也不参与英雄死亡状态机（死了就是没了，不复活）。
#
# 【已知重复，是故意的】本文件的移动逻辑（move_to / _move_tick / _approach_and_attack）
#   与 hero.gd 有重复。等**第三个消费者**出现时抽成共享 helper（参照 StaticAttacker 的抽取时机：
#   它是塔到来、第二个消费者出现时才从 base.gd 抽出来的）。现在只有两个消费者就抽属于提前抽象 ——
#   unit_stats.gd 顶部对这条已有同样的判断。
#
# 【「打」这一半复用 StaticAttacker】既不新建 MobileAttacker，也不让 StaticAttacker 支持移动：
#   · 冷却 / Combat.damage / 攻击线 / 闪白 已经是被抽取过的唯一实现（hero.gd 一份、StaticAttacker 一份），
#     再抄进兵就是第三份 → 兵**组合**一个 StaticAttacker，只调它的 try_attack()。
#   · 但**不调它的 tick()** —— tick() 里写死「够不着就是够不着」（不移动的炮台语义），
#     而兵的移动决策（该不该走过去）属于行为状态机，留在本文件。
#
# 【组】selectable + unit（框选第一档，与英雄同档）+ **soldiers**（怪物索敌第二档：英雄 > 兵 > 建筑）。
#   **不进 building** —— 兵不是建筑，不该被「建筑档」框选逻辑吃掉。
# 【碰撞层】层 3「友方单位」+ mask 1「地形」，**与塔一致**：
#   怪的 collision_mask = 5 含层 3 → 兵能挡路（这是「移动的防线」成立的前提）；
#   兵之间不互推（本刀不做 Crowd 位置松弛），兵也不撞英雄/塔（mask 只有地形）。
# 【死亡】兵没有灵魂（没有 HeroProgress）：血空就地消失，不复活、不掉钱、不发 enemy_died。
class_name Soldier
extends CharacterBody2D

const GROUP_ENEMIES := "enemies"     # 与 enemy.gd 的 GROUP_ENEMIES 一致
const GROUP_ALL_UNITS := "units_all"  # 牧师找友军用（与光环/技能同一份口径 ✓）
const GROUP_SOLDIERS := "soldiers"   # 怪物索敌第二档（enemy.gd 读它）

# 占位贴图的显示边长（比英雄的 48 小一圈，调试时肉眼能分辨兵和英雄）。
const DEBUG_SPRITE_SIZE := 40.0

@export var soldier_data: SoldierData

# 光环发射器（第十五刀 A3）：兵也能当光环持有者（旗手兵）—— 与英雄/塔同一套 3 行接线。
var _aura_emitter: AuraEmitter = null

# 技能（第十五刀 U2-改）：与 UnitStats 同构的通用能力 —— 兵也能有技能 ✓
var _unit_skills := UnitSkills.new()
@export var owner_peer_id: int = 0     # 谁的兵 —— 决定吃谁的天赋格（也是 SELF 作用域的来源）
@export var pick_radius: float = 20.0  # 点选命中半径（selectable）
@export var arrive_radius: float = 4.0 # 到达判定半径

# 属性面板靠 stats 字段认单位（hero_stats_panel：u.get("stats") != null）——兵因此自动可展示。
var stats: StatBlock = StatBlock.new()
# 战斗层读数：由 _refresh_combat_copies() 从 StatBlock **最终值**刷新（重算时刷一次，不是每帧查）。
var max_hp: float = 0.0
var current_hp: float = 0.0
var attack_power: float = 0.0
var defense: float = 0.0
var attack_range: float = 0.0
var move_speed: float = 0.0
var aggro_radius: float = 220.0
var icon: Texture2D = null

# 攻击类型 / 护甲类型：与塔/基地一致，**先存字段，本刀不用它算伤害**。
var attack_type: StringName = &"normal"
var armor_type: StringName = &"light"

# ---------- 指令状态（三条互斥的指令 + 待机）----------
var move_target: Vector2 = Vector2.ZERO        # 右键点地面：纯移动
var attack_target: Node = null                 # 右键点敌方：指定目标，**接管移动**
var attack_move_target: Vector2 = Vector2.ZERO  # A + 左键：攻击移动的目标点

var _acq_target: Node2D = null      # 【兵海】索敌缓存（8 帧错相 ✓ 每帧只做廉价校验 ✓）
var _has_move_order := false
var _attack_move_active := false
var _dead := false

var _unit_stats: UnitStats = null
var _cond_runner: ConditionRunner = null   # 批 12-B：条件效果（共用行为对象）
var _cond_last_ratio: float = 1.0          # 上一次血量比例（掉血/回血都靠它发现变化）
var _attacker: StaticAttacker = null
# ---------- 运行时效果容器（第十二刀）----------
# key = 来源 uid，value = Array[CardEffect]。**放节点、不放 .tres**：它是「当前被施加了什么」，
# 不是设计时定义（ARCHITECTURE §十七：来源各异、应用统一；本刀无写入方，容器先立起来）。
var active_effects: Dictionary = {}
# 存活秒数：**节点自记、累加 delta**，不用墙钟（暂停 / 时间缩放 / headless 快跑下都跟游戏时间一致）。
# 给 TIME_AFTER 类条件效果用；也进 unit_context 快照（CTX_ALIVE_TIME）。
var alive_time: float = 0.0

@onready var selection_ring: Node2D = get_node_or_null("SelectionRing")
@onready var attack_line: Node2D = get_node_or_null("AttackLine")

func _ready() -> void:
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	# 入组写在代码里（不写 .tscn）：场景预置的、基地生产的、自检造的实例都会自动进组。
	add_to_group("selectable")      # 所有可选对象（点选）
	add_to_group("unit")            # 框选第一档：英雄、兵
	add_to_group(GROUP_SOLDIERS)    # 怪物索敌第二档：英雄 > 兵 > 建筑
	add_to_group("units_all")       # 吃属性层的单位（第十三刀：光环 / 技能按这个组查范围）
	set_selected(false)

	if soldier_data == null:
		push_warning("[Soldier] soldier_data 为空：数值全为 0，只会站着不动")
		return

	icon = soldier_data.icon
	aggro_radius = soldier_data.aggro_radius
	_ensure_visual()

	# 先建攻击器，再算属性 —— 这样 _refresh_combat_copies() 能一次性把数值刷进去
	_attacker = StaticAttacker.new(self, attack_line)
	_unit_stats = UnitStats.new()
	_unit_stats.setup(soldier_data, owner_peer_id)
	stats = _unit_stats.stats
	recalculate_stats()
	current_hp = max_hp
	# 【批 12-B】条件效果就位：与 halo/技能同一条线（单位是容器 ✓ 条件对谁都一样 ✓）
	_cond_runner = ConditionRunner.new()
	_cond_runner.setup(self)
	_cond_last_ratio = 1.0
	_setup_auras()      # 光环（A3）：白板上有 auras 才建发射器
	_unit_skills.setup(self, soldier_data)   # 技能（U2-改）：白板有 skills 就有 ✓

	# 抽卡 / 移除卡 / 进化 → 已有的兵一起更新（与 tower.gd 同一口径：
	# signal 不带 peer_id，多玩家时别的玩家抽卡也会把这兵白算一次，但读的是它自己的 owner 的天赋格，结果正确）。
	EventBus.talent_slot_updated.connect(_on_talent_slot_updated)

	print("[Soldier] %s hp=%.1f/%.1f 攻=%.1f 防=%.1f 射程=%.1f 移速=%.1f 撞见=%.1f 归属=%d"
		% [name, current_hp, max_hp, attack_power, defense, attack_range, move_speed, aggro_radius, owner_peer_id])

func _exit_tree() -> void:
	_clear_auras()      # 身体没了 → 写出去的 aura:* 必须撤回（A3）
	_unit_skills.clear_all()
	if EventBus.talent_slot_updated.is_connected(_on_talent_slot_updated):
		EventBus.talent_slot_updated.disconnect(_on_talent_slot_updated)

# ---------- 光环（第十五刀 A3）----------

func _setup_auras() -> void:
	if soldier_data == null or soldier_data.auras.is_empty():
		return
	_aura_emitter = AuraEmitter.new()
	_aura_emitter.setup(self, soldier_data.auras)

func _clear_auras() -> void:
	if _aura_emitter != null:
		_aura_emitter.clear_all()

# ---------- 属性 ----------

func _on_talent_slot_updated(_cards: Array) -> void:
	recalculate_stats()

# 统一视图（第十二刀）：与重算共用同一份来源收集实现（UnitStats.collect_sources）
func _collect_effect_sources() -> Array:
	if _unit_stats == null:
		return []
	return _unit_stats.collect_sources(active_effects)

# 唯一的属性入口。兵不重算任何「等级 / 台账」——那两段输入只有英雄有（见 UnitStats 顶部注释）。
func recalculate_stats() -> void:
	if _unit_stats == null:
		return
	_unit_stats.recalculate(active_effects, alive_time)
	_refresh_combat_copies()
	# 血上限可能因为卡的变动而变小 → 把当前血夹回来（**不回血**，与 hero/tower 同口径：只夹不回）。
	if current_hp > 0.0:
		current_hp = minf(current_hp, max_hp)

func _refresh_combat_copies() -> void:
	max_hp = stats.get_final(StatBlock.StatType.MAX_HP)
	attack_power = stats.get_final(StatBlock.StatType.ATTACK)
	defense = stats.get_final(StatBlock.StatType.DEFENSE)
	attack_range = stats.get_final(StatBlock.StatType.ATTACK_RANGE)
	move_speed = stats.get_final(StatBlock.StatType.MOVE_SPEED)
	if _attacker != null:
		_attacker.attack_power = attack_power
		_attacker.attack_range = attack_range
		# 攻速走 Combat（读 StatBlock 最终攻速，不是白板原始值）
		_attacker.attack_interval = Combat.attack_interval(stats.get_final(StatBlock.StatType.ATTACK_SPEED))

# ---------- 表现 ----------

func _ensure_visual() -> void:
	if soldier_data == null:
		return
	if soldier_data.model_scene != null:
		add_child(soldier_data.model_scene.instantiate())
	elif icon != null:
		# 占位用，**不属于战斗逻辑**（icon 是 1536×1536，不缩放会铺满视野）
		var spr := Sprite2D.new()
		spr.name = "DebugIconPlaceholder"
		spr.texture = icon
		var w := float(icon.get_width())
		if w > 0.0:
			spr.scale = Vector2.ONE * (DEBUG_SPRITE_SIZE / w)
		add_child(spr)

# ---------- 选中（只影响表现：脚下的圈）----------

func set_selected(v: bool) -> void:
	if selection_ring != null:
		selection_ring.visible = v

func is_selected() -> bool:
	return selection_ring != null and selection_ring.visible

# ---------- 指令（SelectionController 调）----------

# 右键点地面：**纯移动**，路上不自动攻击（war3 规矩，与 hero.gd 同口径）。
func move_to(target: Vector2) -> void:
	move_target = target
	_has_move_order = true
	attack_target = null            # 后下的指令覆盖前一条
	_attack_move_active = false

# 右键点敌方：指定攻击目标，**接管移动**（走进 attack_range 停下开打；目标跑开就跟上去）。
func attack_order(target) -> void:
	if target == null or not is_instance_valid(target):
		return
	attack_target = target
	_has_move_order = false
	_attack_move_active = false

# A + 左键：攻击移动 —— 走向目标点，**路上撞见敌人就停下打，打完继续走向目标点**。
func attack_move_to(target: Vector2) -> void:
	attack_move_target = target
	_attack_move_active = true
	attack_target = null
	_has_move_order = false

func is_moving() -> bool:
	return _has_move_order or _attack_move_active

func is_attack_moving() -> bool:
	return _attack_move_active

func has_attack_order() -> bool:
	return attack_target != null

# ---------- 每帧决策：指定目标 > 攻击移动 > 纯移动 > 待机 ----------

func _physics_process(delta: float) -> void:
	if _dead or soldier_data == null:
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
	_unit_skills.tick(delta, soldier_data)   # 技能：冷却 + 自动施放（U2-改）

	# 冷却推进：打谁 / 走不走由本文件决定，但**攻击间隔归 StaticAttacker 管**
	# （_attack_cd 只有它持有，不在兵里再存一份）。这里**不调 tick()** ——
	# tick() 会顺手做一次「射程内最近敌人」的索敌并开打，那会让「纯移动」也自动攻击。
	_attacker.advance_cooldown(delta)

	# 1) 指定攻击目标（战斗命令，接管移动）
	if attack_target != null:
		if not is_instance_valid(attack_target) or _target_dead(attack_target):
			attack_target = null            # 目标死了 / 被移除 → 清空，回到其它分支
		else:
			_approach_and_attack(attack_target)
			return

	# 2) 攻击移动：路上撞见谁就停下打，打完继续走
	if _attack_move_active:
		var foe := _nearest_enemy_in(aggro_radius)
		if foe != null:
			_approach_and_attack(foe)
			return
		_attack_move_tick()
		return

	# 3) 纯移动：**路上不自动攻击**（想边走边打要用 A + 左键）
	if _has_move_order:
		_move_tick()
		return

	# 4) 待机：**不追敌**，但射程内的敌人照打（与英雄的「站定自动攻击」同口径）
	velocity = Vector2.ZERO
	# 【牧师】走的是另一条路：只对**受伤最重的友军**施法 ✓ 从不打敌人 ✓（第十六刀批 2）
	if _is_healer():
		var hurt := _nearest_hurt_ally_in(attack_range)
		if hurt != null:
			_attacker.try_heal(hurt, attack_power)
		return
	var auto_target := _acquire_enemy(attack_range)
	if auto_target != null:
		_attacker.try_attack(auto_target)
	# ---------- 兵海：位置松弛（末尾独立一步 ✓ 不干扰上面的移动逻辑 ✓）----------
	# 老项目直接改 position 再过 GameMap.is_walkable()；我们单位是 CharacterBody2D + move_and_slide ✓
	# 所以「把推力加进速度再走一次」等价且**更安全** ✓（不会把兵瞬移进墙里 ✗）
	var crowd_push := Crowd.push_for(self, get_tree().get_nodes_in_group(GROUP_ALL_UNITS))
	if crowd_push != Vector2.ZERO:
		var before := global_position
		velocity = crowd_push * 60.0      # MAX_PUSH 6px/帧 ≈ 360px/s ✓
		move_and_slide()
		velocity = Vector2.ZERO
		# ⚠️ **深重叠时 `move_and_slide` 可能整段被挡掉** ✗（两个圆重叠 22px 时实测一动不动 ✓）→
		#   回退成**直接推一点**（老项目 `crowd.gd` 本来就是直接改 position ✓ 我们只是优先用物理、失败才回退 ✓）
		if global_position.distance_to(before) < 0.5:
			global_position = before + crowd_push


func _target_dead(t) -> bool:
	return t.has_method("is_dead") and t.is_dead()

# 【兵海】带节流的索敌（HANDOFF A.4 的适配写法 ✓）：
#   ① **每帧**照旧做廉价校验（无效 / 已死 / 跑出半径 → 立刻作废 ✓ 不等 8 帧 ✗）—— 保证「即时反应」不退化 ✓
#   ② **只有到本单位的相位**才真的「重新搜最近」✓（8 帧一次 ✓ 按 instance_id 错开 ✓）
#   ③ 缓存为空 + 未到相位时返回 null ✓（这一帧就是没目标 ✓ 不是「发呆 8 帧」✗ —— 移动/攻击逻辑照常跑 ✓）
func _acquire_enemy(radius: float) -> Node2D:
	Crowd.acq_checks += 1
	if _acq_target != null:
		# ⚠️ 廉价校验必须含 **`is_in_group`** ✗ —— 规格 A.4 列的四条是「无效 / 已死 / **移出组** / 距离」✓，
		#   漏了它就会出现「目标已经不算敌人了、兵还在打它」✓（Z89 首版就是这么红的 ✓）
		if not is_instance_valid(_acq_target) or _target_dead(_acq_target) \
			or not _acq_target.is_in_group(GROUP_ENEMIES) \
			or global_position.distance_to((_acq_target as Node2D).global_position) > radius:
			_acq_target = null                    # 廉价校验不过 → 立刻作废 ✓
	if _acq_target != null:
		return _acq_target
	if not Crowd.stagger_ok(self):
		return null                               # 没到相位：这一帧不重搜 ✓
	Crowd.acq_searches += 1
	_acq_target = _nearest_enemy_in(radius)
	return _acq_target

# 朝一个**地面点**走一步。返回 true = 到达（含「这一帧跨过了目标点」——
# 与 hero.gd._move_tick 同口径，避免单位在目标点两侧来回抖）。
func _step_toward(target: Vector2) -> bool:
	var to_target := target - global_position
	if to_target.length() <= arrive_radius:
		return true
	# 不做寻路：直线走。mask 含层 1（地形），有墙会沿墙滑 —— 本刀不处理绕行。
	velocity = to_target.normalized() * move_speed
	move_and_slide()
	var after := target - global_position
	return after.length() <= arrive_radius or after.dot(to_target) <= 0.0

func _move_tick() -> void:
	if _step_toward(move_target):
		_finish_move()

func _finish_move() -> void:
	global_position = move_target
	velocity = Vector2.ZERO
	_has_move_order = false

func _attack_move_tick() -> void:
	if _step_toward(attack_move_target):
		velocity = Vector2.ZERO
		_attack_move_active = false

# 走向指定目标；进了 attack_range 就停下打。目标跑开就跟上去，始终保持在攻击距离内。
func _approach_and_attack(target) -> void:
	if not (target is Node2D):
		return
	var to_target: Vector2 = (target as Node2D).global_position - global_position
	if to_target.length() > attack_range:
		velocity = to_target.normalized() * move_speed
		move_and_slide()
		return
	velocity = Vector2.ZERO
	_attacker.try_attack(target)

# 半径内最近的敌人（跳过已死的）。group + 距离比较，**不用 Area2D**（与 hero/enemy 同款）。
# 【角色】牧师（SoldierData.Role.HEALER ✓）—— 治疗量就是它白板上的 `attack` ✓ 不另开字段 ✓
func _is_healer() -> bool:
	return soldier_data != null and int(soldier_data.role) == int(SoldierData.Role.HEALER)

# 牧师的目标：**同一阵营**里、血最不满的友军（血比最低 ✓ 并列取最近 ✓）
#   · 走 `units_all` 组（五类单位都在 ✓ 与光环/技能同一份口径 ✓）
#   · 只认**同 owner**（`unit_owner_id()` ✓ U2-改 的统一访问器 ✓）—— 不会去奶对面的怪 ✓
func _nearest_hurt_ally_in(radius: float) -> Node2D:
	var my_owner := unit_owner_id()
	var best: Node2D = null
	var best_ratio := 1.0
	var best_d := INF
	for n in get_tree().get_nodes_in_group("units_all"):
		if not (n is Node2D) or not is_instance_valid(n) or n == self:
			continue
		if n.has_method("is_dead") and n.is_dead():
			continue
		if not n.has_method("unit_owner_id") or n.unit_owner_id() != my_owner:
			continue
		var mx: float = float(n.stats.get_final(StatBlock.StatType.MAX_HP)) if n.get("stats") != null else 0.0
		if mx <= 0.0:
			continue
		var ratio: float = clampf(float(n.current_hp) / mx, 0.0, 1.0)
		if ratio >= 0.999:
			continue          # 满血的不用奶 ✓
		var d: float = global_position.distance_to((n as Node2D).global_position)
		if d > radius:
			continue
		if ratio < best_ratio - 0.001 or (absf(ratio - best_ratio) <= 0.001 and d < best_d):
			best_ratio = ratio
			best_d = d
			best = n
	return best

# ⚠️ 牧师**从不索敌**：这一条写在函数**本身**里 ✗ 而不是只在待机分支里判 ✓
#   （只在分支里判的话，任何直接调本函数的路径都会漏 ✓ 自检 Z81 就是抓住这个的 ✓）
#   副作用是对的：牧师的「攻击移动」因此退化成纯移动 ✓ 不会傻乎乎冲向敌人 ✓
func _nearest_enemy_in(radius: float) -> Node2D:
	if _is_healer():
		return null
	var best: Node2D = null
	var best_d := INF
	for n in get_tree().get_nodes_in_group(GROUP_ENEMIES):
		if not (n is Node2D) or not is_instance_valid(n):
			continue
		if n.has_method("is_dead") and n.is_dead():
			continue
		var d: float = global_position.distance_to((n as Node2D).global_position)
		if d <= radius and d < best_d:
			best_d = d
			best = n
	return best

# ---------- 受击与死亡 ----------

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
# 供怪 / 自检查询：enemy.gd 的 _nearest_in_group / _valid_locked 都靠它跳过已死的目标。
func is_dead() -> bool:
	return _dead

# 【统一访问器】命令卡只问「有没有技能书」✓
# 【统一访问器（第十五刀 U2-改）】命令卡 / 面板只问能力，**不问「你是什么类型」**：
#   · `unit_data()`   —— 它的白板（技能 / 光环 / 能造什么，全在这一份数据里）
#   · `unit_owner_id()` —— 谁的单位（决定命令卡能不能点：不是你的单位照样显示，只是置灰 ✓ war3 同款）
func unit_data() -> UnitData:
	return soldier_data

func unit_owner_id() -> int:
	return owner_peer_id
# 条件效果的行为对象（批 12-B）：攻击前钩子与自检都要用它 ✓
func condition_runner() -> ConditionRunner:
	return _cond_runner

func skill_book() -> SkillBook:
	return _unit_skills.book

# 血空：就地消失。兵没有灵魂 —— 死了就是没了，不复活、不掉钱、不发 enemy_died。
# （英雄是「不 queue_free、原地复活」，基地是「游侠模式」，塔是「原地消失」，兵与塔同档。）
func die() -> void:
	if _dead:
		return
	_dead = true
	# 【批 4.5】死亡**记录** ✓ —— 回合结束会**原地重建** ✓（用户：死亡单位回合结束复原 ✓）
	GameManager.record_dead_unit("soldier", soldier_data, global_position, owner_peer_id, get_parent())
	current_hp = 0.0
	_clear_auras()      # 死亡立刻撤光环（A3；与 _exit_tree 的清理幂等）
	_unit_skills.clear_all()   # 技能同理（U2-改）
	if _cond_runner != null:
		_cond_runner.clear_all()   # 条件效果的层/门条目同理（批 12-B）
	queue_free()
